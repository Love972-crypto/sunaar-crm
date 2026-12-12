import 'dart:async';
import 'dart:math';

import 'package:anvatrix_ds/anvatrix_ds.dart';
import 'package:confetti/confetti.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show kIsWeb, visibleForTesting;
import 'package:flutter/material.dart';
import 'package:geolocator/geolocator.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import '../../core/date_format.dart';
import '../../core/hrms_clay.dart';
import '../../core/responsive.dart';
import '../../core/snackbars.dart';
import '../../core/nav_source.dart';
import '../../core/theme.dart';
import '../../models/punch_result.dart';
import '../../services/attendance_api.dart';
import '../../services/location_service.dart';
import '../../state/app_state.dart';
import '../../state/loading_controller.dart';
import '../../widgets/app_button.dart';
import '../../widgets/app_chip.dart';
import '../../widgets/app_confirm.dart';
import '../../widgets/app_error_state.dart';
import '../../widgets/attendance_history_view.dart';
import '../../widgets/attendance_ui.dart';
import '../../widgets/brand_loading_view.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/liquid_glass.dart';
import 'app_shell.dart';

/// The punch screen's page-level gutter — the inset the header card and the
/// body below it share. Carries `context.workforceHeaderPadding`; keyed so the
/// banded padding is measurable at every width.
const Key punchHeaderKey = ValueKey<String>('punch-header');

/// What sits under that header — the timers, the big button, the secondary
/// actions and the shortcut cards. Carries `context.workforceBodyPadding`.
const Key punchBodyKey = ValueKey<String>('punch-body');

/// PunchInOutPage (Day 53) — the employee hero attendance screen. One state-aware button
/// (PUNCH IN green / PUNCH OUT red), live distance-to-branch, shift + today's status, and a
/// full GPS-permission + error state machine (no blank screens). State loads from a single
/// GET /v1/attendance/today (state + branch geo + shift). The server is authoritative on the
/// geofence/fine; the local distance is informational only.
class PunchInOutPage extends StatefulWidget {
  const PunchInOutPage({super.key, this.forceWeb});

  /// Test seam: force the WEB permission/fix flow on the Flutter VM. `kIsWeb` is a const
  /// `false` under `flutter test`, so the web branches are otherwise unreachable in tests.
  /// Production never passes this (the router builds `const PunchInOutPage()`).
  @visibleForTesting
  final bool? forceWeb;

  @override
  State<PunchInOutPage> createState() => _PunchInOutPageState();
}

class _PunchInOutPageState extends State<PunchInOutPage> {
  TodayStatus? _today;
  String? _loadError;
  bool _loading = true;

  bool _servicesOn = true;
  LocationPermission _perm = LocationPermission.denied;
  Position? _fix;
  bool _gpsBusy = false;
  String? _gpsError;

  bool _punching = false;
  bool _endingDay =
      false; // guards the End-day confirm against a double-tap (re-entrancy)
  DateTime? _rateLimitedUntil;
  Timer? _rateLimitTicker;

  bool _didInit = false;
  late final ConfettiController _confetti = ConfettiController(
    duration: const Duration(milliseconds: 1200),
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_didInit) return;
    _didInit = true;
    _init();
  }

  @override
  void dispose() {
    _rateLimitTicker?.cancel();
    _confetti.dispose();
    super.dispose();
  }

  bool get _permGranted =>
      _perm == LocationPermission.always ||
      _perm == LocationPermission.whileInUse;

  // True on the Flutter web target (or when a test forces it). Web has no OS settings
  // screens and no separate permission step — the browser prompts inline at getCurrentPosition.
  bool get _isWeb => widget.forceWeb ?? kIsWeb;

  // ── data + GPS ────────────────────────────────────────────────────────────────
  Future<void> _init() async {
    setState(() {
      _loading = true;
      _loadError = null;
    });
    try {
      final api = context.read<AttendanceApi>();
      final loc = context.read<LocationService>();
      final t = await api.today();
      // Geolocation is BEST-EFFORT: a web permission/plugin hiccup must NEVER fail the
      // whole page once the data has loaded. Default to off/denied on any error so the
      // page renders + shows the grant-location prompt instead of "could not load".
      bool on = false;
      LocationPermission perm = LocationPermission.denied;
      try {
        on = await loc.isServiceEnabled();
        perm = await loc.checkPermission();
      } catch (_) {
        /* geolocation unavailable on this browser/permission state — render anyway */
      }
      if (!mounted) return;
      setState(() {
        _today = t;
        _servicesOn = on;
        _perm = perm;
        _loading = false;
      });
      if (on && _permGranted) await _acquireFix();
    } on DioException catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _loadError = e.type == DioExceptionType.connectionError
            ? 'Could not reach the server. Check your connection and retry.'
            : 'Could not load attendance. Please try again.';
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _loadError = 'Could not load attendance. Please try again.';
      });
    }
  }

  Future<void> _refreshToday() async {
    try {
      final t = await context.read<AttendanceApi>().today();
      if (mounted) setState(() => _today = t);
    } catch (_) {
      /* keep current */
    }
  }

  Future<void> _acquireFix() async {
    setState(() {
      _gpsBusy = true;
      _gpsError = null;
    });
    try {
      final pos = await context.read<LocationService>().currentFix();
      if (!mounted) return;
      setState(() {
        _fix = pos;
        _gpsBusy = false;
        _gpsError = null;
        // WEB has no explicit "permission granted" callback — a returned fix IS the proof the
        // browser allowed us, so flip the gate here (else the punch UI would never render).
        if (_isWeb) _perm = LocationPermission.whileInUse;
      });
    } catch (e) {
      if (!mounted) return;
      // NEVER strand the user on the silent "Grant access" card. On web, classify the failure
      // and route to an ACTIONABLE card (block → unblock guidance · dismissed/slow → Retry).
      if (_isWeb) {
        await _routeWebFixFailure(e);
        return;
      }
      setState(() {
        _gpsBusy = false;
        _gpsError =
            "Couldn't get your location — move to an open area and try again.";
      });
    }
  }

  // Web-only: after getCurrentPosition() fails, re-read the browser permission to tell a
  // permanent BLOCK (must be re-allowed via the address-bar site settings) apart from a
  // dismissed prompt / slow-or-unavailable fix (just Retry). Either way the user is never left
  // staring at an unchanged "Grant access" card with no idea what went wrong.
  Future<void> _routeWebFixFailure(Object error) async {
    final loc = context.read<LocationService>();
    var perm = LocationPermission.denied;
    try {
      perm = await loc.checkPermission();
    } catch (_) {
      /* permissions API unavailable on this browser — fall through to the retryable path */
    }
    if (!mounted) return;
    setState(() {
      _gpsBusy = false;
      if (perm == LocationPermission.deniedForever) {
        _perm = LocationPermission
            .deniedForever; // → the web "blocked for this site" card
        return;
      }
      // Past the prompt but no fix (dismissed / timeout / position unavailable). Treat the gate
      // as satisfied so the body falls through to the error+Retry card (_fix stays null). The
      // card title already says "Couldn't get your location"; this message is the action to take.
      _perm = LocationPermission.whileInUse;
      _gpsError = _webLocationErrorMessage(error);
    });
  }

  String _webLocationErrorMessage(Object error) {
    if (error is TimeoutException) {
      return "This is taking too long. Make sure location is allowed for this site (the lock icon "
          "in the address bar) and your computer's location is on, then tap Retry.";
    }
    final raw = error.toString().trim();
    final detail = raw.isNotEmpty && raw != 'no-fix'
        ? ' Browser says: $raw.'
        : '';
    return "Allow location for this site (the lock icon in the address bar) and turn on your "
        "computer's location, then tap Retry.$detail";
  }

  Future<void> _requestPermission() async {
    // On WEB there is no separate OS permission step — the browser shows its own prompt the
    // moment we read the position (Geolocator.requestPermission() can THROW on web). So on web
    // we just attempt the fix: _acquireFix() triggers the prompt via getCurrentPosition AND
    // classifies the outcome itself (granted → punch UI · blocked → unblock card · dismissed/
    // slow → Retry card). No more silently swallowing the failure.
    if (_isWeb) {
      await _acquireFix();
      return;
    }
    final p = await context.read<LocationService>().requestPermission();
    if (!mounted) return;
    setState(() => _perm = p);
    if (_permGranted) await _acquireFix();
  }

  // ── punch / break / end-day actions ─────────────────────────────────────────────
  // The big button's tap, routed by the current state (the label always tells the user what happens):
  //   not_punched_in → fresh PUNCH IN · on_break → PUNCH IN (resume) · working → PUNCH OUT, which
  //   BEFORE shift-end starts a BREAK (recoverable) and AFTER shift-end confirms END-OF-DAY.
  Future<void> _onPrimaryTap() async {
    final today = _today;
    if (today == null) return;
    if (today.isOnBreak) {
      await _perform(
        (api, lat, lng, acc, mock) =>
            api.punchIn(lat: lat, lng: lng, accuracyM: acc, isMock: mock),
      );
      return;
    }
    if (today.isPunchedIn) {
      if (_isAfterShiftEnd) {
        await _confirmAndEndDay(
          afterShift: true,
        ); // post-shift → confirm before closing (locked OT rule)
      } else {
        // During the shift a PUNCH OUT becomes a BREAK — the day stays open (accidental-punch-out safe).
        await _perform(
          (api, lat, lng, acc, mock) =>
              api.punchOut(lat: lat, lng: lng, accuracyM: acc, isMock: mock),
        );
      }
      return;
    }
    await _perform(
      (api, lat, lng, acc, mock) =>
          api.punchIn(lat: lat, lng: lng, accuracyM: acc, isMock: mock),
    );
  }

  // The explicit "Take a break" secondary button.
  Future<void> _onTakeBreak() => _perform(
    (api, lat, lng, acc, mock) =>
        api.breakStart(lat: lat, lng: lng, accuracyM: acc, isMock: mock),
  );

  // The "End day" / "End day early" secondary action — always confirmed (no re-punch-in after).
  // _endingDay guards against a fast double-tap opening two confirm dialogs / two endDay calls
  // (the tap can fire twice before the modal route mounts).
  Future<void> _confirmAndEndDay({required bool afterShift}) async {
    if (_punching ||
        _endingDay ||
        _today == null ||
        _fix == null ||
        _rateLimited) {
      return;
    }
    setState(() => _endingDay = true);
    try {
      final res = await showAppConfirm(
        context,
        title: afterShift ? 'End your day?' : 'End day early?',
        message: afterShift
            ? "Your shift is over. End the day now? You won't be able to punch in again today."
            : "End your day before your shift ends? You won't be able to punch in again today.",
        confirmLabel: 'End day',
        cancelLabel: 'Not yet',
        danger: true,
        icon: Icons.logout_rounded,
      );
      if (!res.confirmed || !mounted) return;
      await _perform(
        (api, lat, lng, acc, mock) =>
            api.endDay(lat: lat, lng: lng, accuracyM: acc, isMock: mock),
      );
    } finally {
      if (mounted) setState(() => _endingDay = false);
    }
  }

  // Shared runner: loading overlay + success toast + state refresh + the existing error machine.
  Future<void> _perform(
    Future<PunchResult> Function(
      AttendanceApi api,
      double lat,
      double lng,
      double? acc,
      bool mock,
    )
    call,
  ) async {
    final fix = _fix;
    if (_punching || _today == null || fix == null) return;
    if (_rateLimited) return;
    final api = context.read<AttendanceApi>();
    setState(() => _punching = true);
    try {
      final res = await context.runLoading<PunchResult>(
        () => call(
          api,
          fix.latitude,
          fix.longitude,
          fix.accuracy.isFinite ? fix.accuracy : null,
          fix.isMocked,
        ),
      );
      if (!mounted) return;
      setState(() => _punching = false);
      // D192 — the device was offline: the punch is queued + will sync on reconnect.
      // Don't celebrate/flip state or re-fetch (there's nothing new server-side yet).
      if (res.queued) {
        AppSnack.globalWarning(
          'Saved offline — it will sync automatically when you\'re back online.',
        );
        return;
      }
      if (res.isCelebration) _confetti.play();
      _showSuccess(res);
      await _refreshToday(); // button flips to the new state
    } on DioException catch (e) {
      if (!mounted) return;
      setState(() => _punching = false);
      await _handleError(e);
    } catch (_) {
      if (!mounted) return;
      setState(() => _punching = false);
      AppSnack.error(context, 'Could not record your punch. Please try again.');
    }
  }

  // Best-effort "are we past today's shift end?" — drives whether the big PUNCH OUT button starts a
  // break (before) or confirms END-OF-DAY (after). The SERVER is authoritative (punch-out always
  // starts a break; end-day always closes), so a boundary mis-read only ever costs ONE extra tap.
  // Overnight shifts (end <= start) return false → punch-out = break; the user ends via the End-day link.
  bool get _isAfterShiftEnd {
    final today = _today;
    final end = today?.shiftEnd;
    if (end == null) return false;
    final ep = end.split(':');
    if (ep.length != 2) return false;
    final eh = int.tryParse(ep[0]);
    final em = int.tryParse(ep[1]);
    if (eh == null || em == null) return false;
    final start = today?.shiftStart?.split(':');
    if (start != null && start.length == 2) {
      final sh = int.tryParse(start[0]);
      final sm = int.tryParse(start[1]);
      if (sh != null && sm != null && (eh * 60 + em) <= (sh * 60 + sm)) {
        return false; // overnight shift — don't auto-confirm-close from the big button
      }
    }
    final now = DateTime.now();
    return now.isAfter(DateTime(now.year, now.month, now.day, eh, em));
  }

  Future<void> _handleError(DioException e) async {
    final data = e.response?.data;
    final code = data is Map ? data['error']?.toString() : null;
    final status = e.response?.statusCode;

    // A retry-after-timeout / the state moved under us → SOFT info + refresh, not a red error.
    if (code == 'already_punched_in' ||
        code == 'already_punched_out' ||
        code == 'already_on_break' ||
        code == 'day_already_ended') {
      await _refreshToday();
      if (mounted) {
        AppSnack.info(context, switch (code) {
          'already_punched_in' => "You're already punched in.",
          'already_on_break' =>
            "You're already on a break — tap PUNCH IN to resume.",
          'day_already_ended' => "Your day is already ended for today.",
          _ => "You're already punched out for today.",
        });
      }
      return;
    }
    if (status == 429 || code == 'too_many_requests') {
      // Cooldown comes from the server's Retry-After (parsed + clamped by the
      // ApiClient 429 interceptor, which has ALSO already toasted). Fall back to
      // 60s only if the extra is somehow absent.
      final secs = e.requestOptions.extra['__429_retry_after'] as int? ?? 60;
      _startRateLimitCountdown(secs);
      return;
    }
    if (e.type == DioExceptionType.connectionError) {
      if (mounted) {
        AppSnack.error(
          context,
          "No connection — your punch wasn't recorded. Move to better signal and try again.",
        );
      }
      return;
    }
    if (mounted) AppSnack.error(context, _punchErrorMessage(code, data));
    await _refreshToday();
  }

  // Whole seconds left on the rate-limit cooldown (0 when not limited / elapsed).
  int get _rateLimitRemaining {
    final until = _rateLimitedUntil;
    if (until == null) return 0;
    final ms = until.difference(DateTime.now()).inMilliseconds;
    return ms <= 0 ? 0 : (ms / 1000).ceil();
  }

  bool get _rateLimited => _rateLimitRemaining > 0;

  // Drives a live 1s countdown for the punch button (label flips to 'WAIT Ns').
  // The interceptor has already shown the toast; this just powers the on-button
  // timer so the button never sits dead with a stale 'PUNCH IN' label.
  void _startRateLimitCountdown(int seconds) {
    _rateLimitTicker?.cancel();
    if (!mounted) return;
    setState(() {
      _rateLimitedUntil = DateTime.now().add(Duration(seconds: seconds));
    });
    _rateLimitTicker = Timer.periodic(const Duration(seconds: 1), (t) {
      if (!mounted) {
        t.cancel();
        return;
      }
      if (_rateLimitRemaining <= 0) {
        t.cancel();
        setState(() => _rateLimitedUntil = null); // restore the normal label
      } else {
        setState(() {}); // tick the on-button countdown
      }
    });
  }

  String _punchErrorMessage(String? code, dynamic data) {
    switch (code) {
      case 'outside_geofence':
        final d = data is Map ? data['distance_m'] : null;
        final r = data is Map ? data['radius_m'] : null;
        return "You're ${d ?? '?'}m away — you need to be within ${r ?? '?'}m of your branch. "
            'If you are at the branch, your GPS may be weak — move near a window or step outside.';
      case 'mock_location_detected':
        return 'Your location looks simulated. Turn off any mock/fake-GPS app and try again.';
      case 'not_punched_in_today':
        return "You haven't punched in yet today.";
      case 'previous_shift_not_closed':
        return "Your previous shift wasn't closed. Please contact your admin to fix your attendance.";
      case 'already_on_break':
        return "You're already on a break — tap PUNCH IN to resume.";
      case 'day_already_ended':
        return "Your day is already ended. You can't punch in again today.";
      case 'no_branch_assigned':
        return 'You are not assigned to a branch yet. Contact your admin.';
      case 'branch_not_geolocated':
        return "Your branch has no location set. Ask your admin to set it before you can punch.";
      case 'no_shift_assigned':
        return 'No shift assigned — contact your admin.';
      case 'request_in_progress':
        return 'Saving your punch — one moment…';
      default:
        return 'Could not record your punch. Please try again.';
    }
  }

  void _showSuccess(PunchResult res) {
    // Day ended (the ONLY close path).
    if (res.isEnded) {
      final ot = res.overtimeMinutes ?? 0;
      final worked = _fmtDur(res.workedMinutes ?? 0);
      final brk = res.breakMinutesActual ?? 0;
      final tail = brk > 0 ? ' · ${_fmtDur(brk)} break' : '';
      AppSnack.success(
        context,
        ot > 0
            ? 'Day ended — $worked worked (+${_fmtDur(ot)} overtime)$tail.'
            : 'Day ended — $worked worked$tail.',
        title: 'See you tomorrow',
      );
      return;
    }
    // Went on a break — the explicit Break button OR a punch-out during the shift (auto recovery).
    if (res.isOnBreak) {
      AppSnack.info(
        context,
        res.source == 'auto_punch_out'
            ? "You're on a break — tap PUNCH IN when you're back, or End day to finish."
            : "On a break — tap PUNCH IN when you're ready to resume.",
        title: 'On break',
      );
      return;
    }
    // Resumed work from a break.
    if (res.resumed) {
      final brk = res.lastBreakMinutes ?? 0;
      AppSnack.success(
        context,
        brk > 0 ? 'Back to work — break was ${_fmtDur(brk)}.' : 'Back to work.',
        title: "You're in",
      );
      return;
    }
    // Fresh punch-in.
    final time = res.punchInAt != null
        ? formatTime(res.punchInAt!.toLocal())
        : '';
    final late = res.lateMinutes ?? 0;
    if (res.status == 'present') {
      AppSnack.success(
        context,
        'Punched in at $time. Have a great day!',
        title: "You're in",
      );
    } else if (res.hasFine) {
      AppSnack.warning(
        context,
        'Punched in at $time — ${_minLabel(late)} late, ₹${res.lateFineAmount} late fee applied.',
        title: 'Punched in (late)',
      );
    } else {
      AppSnack.warning(
        context,
        'Punched in at $time — ${_minLabel(late)} late.',
        title: 'Punched in (late)',
      );
    }
  }

  // ── format helpers ──────────────────────────────────────────────────────────────
  String _minLabel(int n) => '$n min${n == 1 ? '' : 's'}';

  String _fmtDur(int minutes) {
    final h = minutes ~/ 60;
    final m = minutes % 60;
    if (h == 0) return '${m}m';
    if (m == 0) return '${h}h';
    return '${h}h ${m}m';
  }

  int _haversineM(double lat1, double lng1, double lat2, double lng2) {
    const radius = 6371000.0;
    double toRad(double d) => d * pi / 180;
    final dLat = toRad(lat2 - lat1);
    final dLng = toRad((((lng2 - lng1 + 540) % 360) - 180));
    final a =
        sin(dLat / 2) * sin(dLat / 2) +
        cos(toRad(lat1)) * cos(toRad(lat2)) * sin(dLng / 2) * sin(dLng / 2);
    return (radius * 2 * atan2(sqrt(a), sqrt(1 - a))).round();
  }

  // ── build ─────────────────────────────────────────────────────────────────────
  @override
  Widget build(BuildContext context) {
    return AppShell(
      activeNav: 'attendance',
      child: Stack(
        alignment: Alignment.topCenter,
        children: [
          _responsiveBody(),
          // Confetti overlay — fires only on a clean on-time punch-in.
          ConfettiWidget(
            confettiController: _confetti,
            blastDirectionality: BlastDirectionality.explosive,
            shouldLoop: false,
            numberOfParticles: 18,
            gravity: 0.25,
            colors: const [
              AppColors.primary,
              AppColors.secondary,
              AppColors.success,
            ],
          ),
        ],
      ),
    );
  }

  // On a wide desktop the screen splits into the punch column (left) and the live
  // attendance calendar (right). On phones/tablets it's just the punch column — the
  // calendar lives on its own page, linked from the bottom of the column.
  // True while the punch column would render a FULL-SCREEN spinner (the today fetch OR the GPS
  // fix). Mirrors the two BrandLoadingView branches in _body — keep in sync.
  bool get _punchSpinner {
    if (_loading) return true;
    final t = _today;
    if (t == null || !t.hasBranch || !t.hasShift) return false;
    // Web: the permission prompt + first fix run together and "permission" only flips once a
    // fix returns, so _permGranted is false during the prompt — cover that window explicitly,
    // else the user sees the "Grant access" card while the browser prompt is already open.
    if (_isWeb && _gpsBusy && _fix == null) return true;
    return _servicesOn &&
        _perm != LocationPermission.deniedForever &&
        _permGranted &&
        _fix == null &&
        _gpsBusy;
  }

  Widget _responsiveBody() {
    // ONE page-level loader for ANY full-screen punch-spinner phase, rendered BEFORE the 2-column
    // split — else the punch column AND the calendar each spin at once (the "two BrandLoading" bug).
    if (_punchSpinner) {
      return BrandLoadingView(
        message: _loading ? null : 'Getting your location…',
      );
    }
    if (_loadError != null) return _retry(_loadError!);
    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth < 960) return _body(context);
        return Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(width: 460, child: _body(context, wide: true)),
            VerticalDivider(
              width: 1,
              thickness: 1,
              color: context.colors.softBorder,
            ),
            Expanded(
              child: context.isHrmsClay
                  ? const AttendanceHistoryView(showHeader: true, maxWidth: 680)
                  : DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: context.colors.isDark
                            ? null
                            : AppGradients.pageWash,
                        color: context.colors.isDark
                            ? context.colors.canvas
                            : null,
                      ),
                      child: const AttendanceHistoryView(
                        showHeader: true,
                        maxWidth: 680,
                      ),
                    ),
            ),
          ],
        );
      },
    );
  }

  Widget _body(BuildContext context, {bool wide = false}) {
    if (_loading) return const BrandLoadingView();
    if (_loadError != null) return _retry(_loadError!);
    final today = _today;
    if (today == null) return _retry('Could not load attendance.');
    if (!today.hasBranch) return _deadEnd(branchMissing: true);
    if (!today.hasShift) return _deadEnd(branchMissing: false);

    // GPS gate (the punch button needs a fix).
    if (!_servicesOn) {
      return _infoCard(
        Icons.location_off_rounded,
        'Location is off',
        'Turn on your device location so we can verify you are at your branch.',
        'Turn on location',
        () => context.read<LocationService>().openLocationSettings(),
      );
    }
    if (_perm == LocationPermission.deniedForever) {
      // On web there is no app-settings deep link (openAppSettings is a no-op), so guide the
      // user to the browser's own site-permission control and offer a Retry that re-checks.
      if (_isWeb) {
        return _infoCard(
          Icons.location_disabled_rounded,
          'Location is blocked for this site',
          "Click the lock icon in your browser's address bar, set Location to \"Allow\", and "
              "make sure your computer's location is on — then tap Retry.",
          'Retry',
          _acquireFix,
        );
      }
      return _infoCard(
        Icons.location_disabled_rounded,
        'Location permission blocked',
        'Open settings and allow location for Anvatrix to punch in/out.',
        'Open settings',
        () => context.read<LocationService>().openAppSettings(),
      );
    }
    if (!_permGranted) {
      return _infoCard(
        Icons.my_location_rounded,
        'Location needed to punch',
        'We check you are at your branch when you punch in or out. '
            'Location is used only at punch time, never in the background.',
        'Grant access',
        _requestPermission,
      );
    }
    if (_fix == null) {
      if (_gpsBusy) {
        return const BrandLoadingView(message: 'Getting your location…');
      }
      return _infoCard(
        Icons.gps_off_rounded,
        "Couldn't get your location",
        _gpsError ?? 'Move to an open area and try again.',
        'Retry',
        _acquireFix,
      );
    }
    return _punchUi(context, today, _fix!, wide: wide);
  }

  Widget _punchUi(
    BuildContext context,
    TodayStatus today,
    Position fix, {
    required bool wide,
  }) {
    int? dist;
    bool within = false;
    if (today.hasBranch) {
      dist = _haversineM(
        fix.latitude,
        fix.longitude,
        today.branchLat!,
        today.branchLng!,
      );
      final acc = fix.accuracy.isFinite
          ? fix.accuracy.round().clamp(0, 150)
          : 0;
      within = (dist - acc) <= (today.geofenceRadiusM ?? 100);
    }
    // A fix rougher than ~500 m is a coarse network blend (GPS-less desktop,
    // deep-indoor phone). Annotate it as approximate ONLY when the verdict
    // actually rides on the guess: inside the fence, or outside but near
    // enough that the uncertainty could straddle it. A decisively-outside fix
    // stays a plain red distance no matter how rough the accuracy.
    final coarse = fix.accuracy.isFinite && fix.accuracy > 500;
    final couldStraddle =
        dist != null && (dist - fix.accuracy) <= (today.geofenceRadiusM ?? 100);
    final approxFix = coarse && (within || couldStraddle);
    // `D-401` — the W4 workforce body contract. Punch's only frames are the nine
    // at 390 (`88:3` + the eight state frames), so the MOBILE row is the
    // frame-backed one: gutter 16, pad 16, and a body that stacks at
    // `AnvComponentGeometry.todayPunchGap` (16, not the family's 12 — Punch is
    // the one exception in the Today family, and it holds across all eight state
    // frames). Above 600 the same `workforce*` getters give the wave's 28/24 —
    // convention-backed rather than frame-backed, which is the right answer
    // because this route really does render in a desktop window inside the nav
    // shell, where a 16px gutter would sit wrong beside every adopted sibling.
    // The Today family's measured body (`todayBody`: pad 16, gap 12) is
    // identical to the workforce mobile row, so one getter set serves both.
    // NOT `isCompact ? lg : xl`, whose edge is 900 — the contract's are 600/1024.
    return RefreshIndicator(
      onRefresh: _init,
      child: ListView(
        // The gutter lives on the header/body blocks below, so the 460 cap keeps
        // measuring the CONTENT (as it did when the ListView carried the pad).
        padding: EdgeInsets.zero,
        children: [
          Center(
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxWidth: 460 + (2 * context.workforceGutterX),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Padding(
                    key: punchHeaderKey,
                    padding: context.workforceHeaderPadding,
                    child: _headerCard(context, today, dist, within, approxFix),
                  ),
                  // The header already spent the body's top pad and the gap
                  // below itself, so the column starts flush under it.
                  Padding(
                    key: punchBodyKey,
                    padding: context.workforceBodyPadding,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (today.isPunchedIn && today.punchInAt != null) ...[
                          _workTimerCard(today),
                          const SizedBox(
                            height: AnvComponentGeometry.todayPunchGap,
                          ),
                        ],
                        if (today.isOnBreak &&
                            today.onBreakStartedAt != null) ...[
                          _breakTimerCard(today),
                          const SizedBox(
                            height: AnvComponentGeometry.todayPunchGap,
                          ),
                        ],
                        _bigButton(today),
                        const SizedBox(
                          height: AnvComponentGeometry.todayPunchGap,
                        ),
                        ..._secondaryActions(today),
                        _statusLine(today),
                        // The standalone history link only on phones/tablets — on
                        // desktop the calendar already sits in the right-hand panel.
                        if (!wide) ...[
                          const SizedBox(
                            height: AnvComponentGeometry.todayPunchGap,
                          ),
                          _historyCard(context),
                          // The two shortcut cards are one pair, not two body
                          // sections — their tighter 12 is card geometry.
                          const SizedBox(height: AppSpacing.md),
                          _leaveCard(context),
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
    );
  }

  // Secondary actions under the big button: "Take a break" while working + an "End day" link
  // (the only deliberate day-closer — always confirmed, since there's no re-punch-in after).
  List<Widget> _secondaryActions(TodayStatus today) {
    final children = <Widget>[];
    if (today.isPunchedIn) {
      children.add(
        Center(
          child: AppButton(
            label: 'Take a break',
            icon: Icons.local_cafe_rounded,
            variant: AppButtonVariant.secondary,
            keepLabelOnMobile: true,
            onPressed: (_punching || _rateLimited || _endingDay)
                ? null
                : _onTakeBreak,
          ),
        ),
      );
      children.add(const SizedBox(height: AppSpacing.sm));
      children.add(_endDayLink('End day early'));
      children.add(const SizedBox(height: AppSpacing.md));
    } else if (today.isOnBreak) {
      children.add(_endDayLink('End day'));
      children.add(const SizedBox(height: AppSpacing.md));
    }
    return children;
  }

  Widget _endDayLink(String label) => Center(
    child: TextButton.icon(
      onPressed: (_punching || _rateLimited || _endingDay)
          ? null
          : () => _confirmAndEndDay(afterShift: _isAfterShiftEnd),
      icon: Icon(
        Icons.logout_rounded,
        size: 16,
        color: context.colors.textSecondary,
      ),
      label: Text(
        label,
        style: TextStyle(
          color: context.colors.textSecondary,
          fontSize: 13,
          fontWeight: FontWeight.w600,
        ),
      ),
    ),
  );

  // Branded header: branch name + shift + the live distance-to-branch chip.
  Widget _headerCard(
    BuildContext context,
    TodayStatus today,
    int? dist,
    bool within,
    bool approxFix,
  ) {
    final colors = context.colors;
    return HrmsClaySurface(
      clip: Clip.antiAlias,
      child: Column(
        children: [
          const SizedBox(
            height: 4,
            child: DecoratedBox(
              decoration: BoxDecoration(gradient: AppGradients.action),
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(AppSpacing.lg),
            child: Column(
              children: [
                if (today.branchName != null)
                  Text(
                    today.branchName!,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: colors.textPrimary,
                      fontSize: context.sectionTitleSize,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 0,
                    ),
                  ),
                if (today.hasShift) ...[
                  const SizedBox(height: 5),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(
                        Icons.schedule_rounded,
                        size: 14,
                        color: colors.textSecondary,
                      ),
                      const SizedBox(width: 5),
                      // Flexible + ellipsis so a large accessibility font can't
                      // push the shift line past the card.
                      Flexible(
                        child: Text(
                          'Shift ${today.shiftStart} – ${today.shiftEnd}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: colors.textSecondary,
                            fontSize: 13.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
                const SizedBox(height: AppSpacing.md),
                _distanceChip(context, dist, within, approxFix),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // The live "working time" card — a ticking HH:MM:SS counted from the server-recorded punch-in,
  // NET of the break already taken (Vipin: actual-break-only). Only the inner [_LiveWorkTimer]
  // repaints each second.
  Widget _workTimerCard(TodayStatus today) {
    final brk = today.breakMinutesActual;
    final at = 'Punched in at ${formatTime(today.punchInAt!.toLocal())}';
    return _timerCard(
      accent: AppColors.success,
      label: 'WORKING TIME',
      since: today.punchInAt!,
      offset: Duration(minutes: brk),
      subtitle: brk > 0 ? '$at · ${_fmtDur(brk)} break' : at,
    );
  }

  // The live "on break" card — counts UP from when the current break started. Amber to read as a
  // PAUSE (vs the green work clock). The break gap will fold into break_minutes_actual on resume.
  Widget _breakTimerCard(TodayStatus today) {
    final brk = today.breakMinutesActual;
    return _timerCard(
      accent: AppColors.warning,
      label: 'ON BREAK',
      since: today.onBreakStartedAt!,
      subtitle: brk > 0
          ? 'Tap PUNCH IN to resume · ${_fmtDur(brk)} break so far'
          : 'Tap PUNCH IN to resume',
    );
  }

  // Shared timer-card shell for the work + break clocks (one accent-tinted surface, one live clock).
  Widget _timerCard({
    required Color accent,
    required String label,
    required DateTime since,
    Duration offset = Duration.zero,
    required String subtitle,
  }) {
    return HrmsClaySurface(
      accent: accent,
      clip: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.lg),
        child: Column(
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Container(
                  width: 9,
                  height: 9,
                  decoration: BoxDecoration(
                    color: accent,
                    shape: BoxShape.circle,
                    boxShadow: [
                      BoxShadow(
                        color: accent.withValues(alpha: 0.5),
                        blurRadius: 8,
                        spreadRadius: 1,
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  label,
                  style: TextStyle(
                    color: accent,
                    fontSize: 11.5,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 1.2,
                  ),
                ),
              ],
            ),
            const SizedBox(height: AppSpacing.sm),
            _LiveWorkTimer(since: since, offset: offset, color: accent),
            const SizedBox(height: 6),
            Text(
              subtitle,
              textAlign: TextAlign.center,
              style: TextStyle(
                color: context.colors.textSecondary,
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _statusLine(TodayStatus today) {
    final String text;
    if (today.isPunchedOut) {
      text = "You're done for today.";
    } else if (today.isOnBreak) {
      text = 'On break — tap PUNCH IN when you’re back.';
    } else if (today.isPunchedIn) {
      text = _isAfterShiftEnd
          ? 'Shift over — PUNCH OUT to end your day.'
          : 'Tap PUNCH OUT for a break — your day stays open.';
    } else {
      text = 'Tap to start your day.';
    }
    return Center(
      child: Text(
        text,
        textAlign: TextAlign.center,
        style: TextStyle(color: context.colors.textSecondary, fontSize: 13.5),
      ),
    );
  }

  // A tappable card (phones only) → opens the full attendance calendar page.
  Widget _historyCard(BuildContext context) {
    final colors = context.colors;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: () => context.push('/app/attendance/history'),
        borderRadius: BorderRadius.circular(AppRadius.lg),
        child: HrmsClaySurface(
          padding: const EdgeInsets.all(AppSpacing.md),
          compact: true,
          child: Row(
            children: [
              _shortcutIcon(context, Icons.calendar_month_rounded),
              const SizedBox(width: AppSpacing.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'My attendance history',
                      style: TextStyle(
                        color: colors.textPrimary,
                        fontSize: 14.5,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      'Calendar, monthly summary & fines',
                      style: TextStyle(
                        color: colors.textSecondary,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
              Icon(Icons.chevron_right_rounded, color: colors.textSecondary),
            ],
          ),
        ),
      ),
    );
  }

  // A tappable card (phones only) → the leave hub (apply + balance + history). On desktop the
  // attendance calendar's right-panel already carries the leave entry card.
  Widget _leaveCard(BuildContext context) {
    final colors = context.colors;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        // Leave history is a canonical nav leaf — the validated source renders
        // the shared back icon only for this widget-opened context (§4.7).
        // Push the leaf route directly: the bare `/app/leave` redirect would
        // strip the `?source=` query.
        onTap: () =>
            context.push(withNavSource('/app/leave/history', 'attendance')),
        borderRadius: BorderRadius.circular(AppRadius.lg),
        child: HrmsClaySurface(
          padding: const EdgeInsets.all(AppSpacing.md),
          compact: true,
          child: Row(
            children: [
              _shortcutIcon(context, Icons.event_available_rounded),
              const SizedBox(width: AppSpacing.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'My leave',
                      style: TextStyle(
                        color: colors.textPrimary,
                        fontSize: 14.5,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      'Apply & track your time off',
                      style: TextStyle(
                        color: colors.textSecondary,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
              Icon(Icons.chevron_right_rounded, color: colors.textSecondary),
            ],
          ),
        ),
      ),
    );
  }

  Widget _shortcutIcon(BuildContext context, IconData icon) {
    final iconSurface = context.isHrmsClay
        ? Color.alphaBlend(
            AppColors.primary.withValues(alpha: 0.10),
            context.hrmsClay.porcelain,
          )
        : AppColors.primary.withValues(alpha: 0.10);
    final iconInk = context.isHrmsClay
        ? context.hrmsClay.semanticInk(
            AppColors.primary,
            background: iconSurface,
          )
        : AppColors.primary;
    return Container(
      width: 40,
      height: 40,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: iconSurface,
        borderRadius: BorderRadius.circular(AppRadius.md),
      ),
      child: Icon(icon, size: 20, color: iconInk),
    );
  }

  Widget _distanceChip(
    BuildContext context,
    int? dist,
    bool within,
    bool approxFix,
  ) {
    if (dist == null) return const SizedBox.shrink();
    final ok = within;
    // A coarse fix can only GUESS the distance: the honest chip is a warning
    // "approximate" in BOTH directions — never a confident green "at your
    // branch" or red "5.1 km away" built on a ±multi-km blend.
    final approx = approxFix;
    final label = dist >= 1000
        ? '${(dist / 1000).toStringAsFixed(1)} km away'
        : '${dist}m away';
    final color = approx
        ? AppColors.warning
        : (ok ? AppColors.success : AppColors.error);
    final text = ok
        ? (approx
              ? '≈$label — near your branch (location approximate)'
              : '$label - at your branch')
        : (approx ? '≈$label — location is approximate here' : label);
    final icon = approx
        ? Icons.location_searching_rounded
        : (ok ? Icons.check_circle_rounded : Icons.error_outline_rounded);
    return Center(
      child: context.isHrmsClay
          ? SizedBox(
              height: 36,
              child: Center(
                child: AppChip(
                  label: text,
                  variant: approx
                      ? AppChipVariant.warning
                      : (ok ? AppChipVariant.success : AppChipVariant.danger),
                  icon: icon,
                ),
              ),
            )
          : LiquidGlassPill(
              label: text,
              accent: color,
              ink: color,
              height: 36,
              horizontalPadding: 13,
              fontSize: 13,
              leading: Icon(icon, size: 16, color: color),
            ),
    );
  }

  Widget _bigButton(TodayStatus today) {
    final working = today.isPunchedIn;
    final onBreak = today.isOnBreak;
    final isDone = today.isPunchedOut;
    final remaining = _rateLimitRemaining;
    final rateLimited = remaining > 0;
    final disabled = isDone || rateLimited || _punching || _endingDay;
    // PUNCH OUT (working) is red; PUNCH IN / RESUME (not-in or on-break) is green; DONE is muted.
    final color = isDone
        ? context.colors.textSecondary
        : (working ? AppColors.error : AppColors.success);
    // While cooling, the label is the live countdown (NOT a stale 'PUNCH IN') so
    // the button is never dead-with-a-wrong-label.
    final label = rateLimited
        ? 'WAIT ${remaining}s'
        : (isDone ? 'DONE FOR TODAY' : (working ? 'PUNCH OUT' : 'PUNCH IN'));
    final icon = rateLimited
        ? Icons.hourglass_bottom_rounded
        : (isDone
              ? Icons.check_rounded
              : (working
                    ? Icons.logout_rounded
                    : (onBreak
                          ? Icons.login_rounded
                          : Icons.fingerprint_rounded)));
    final action = isDone
        ? 'Done for today'
        : (working ? 'Punch out' : (onBreak ? 'Resume work' : 'Punch in'));
    final semanticsLabel = rateLimited
        ? '$action, temporarily unavailable, try again in $remaining seconds'
        : action;
    return Center(
      child: Semantics(
        button: true,
        enabled: !disabled,
        label: semanticsLabel,
        child: LayoutBuilder(
          builder: (context, _) {
            final screen = MediaQuery.sizeOf(context).width;
            final size = screen < 380 ? 136.0 : 152.0;
            return AttendancePunchAction(
              size: size,
              accent: color,
              enabled: !disabled,
              onPressed: _onPrimaryTap,
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(icon, size: size * 0.28, color: Colors.white),
                  const SizedBox(height: 4),
                  Text(
                    label,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 15,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 0,
                    ),
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }

  // ── shared state cards ──────────────────────────────────────────────────────────
  // Shared error state — same fetch-and-retry behaviour,
  // rendered by the ONE centralized error component.
  Widget _retry(String message) =>
      AppErrorState(message: message, onRetry: _init);

  Widget _infoCard(
    IconData icon,
    String title,
    String message,
    String action,
    Future<void> Function() onAction,
  ) => Center(
    child: EmptyState(
      icon: icon,
      title: title,
      message: message,
      actionLabel: action,
      onAction: () => onAction(),
    ),
  );

  // An admin viewing their own punch page with a misconfigured branch/shift gets an
  // ACTIONABLE setup link; a plain employee gets "contact your admin".
  Widget _deadEnd({required bool branchMissing}) {
    final role = context.read<AppState>().currentUser?.role ?? '';
    final isAdmin = role == 'super_admin' || role == 'admin';
    if (branchMissing) {
      return Center(
        child: EmptyState(
          icon: Icons.location_off_rounded,
          title: 'Branch location not set',
          message: isAdmin
              ? 'Set your branch location (and assign yourself a branch) before you can punch.'
              : 'Your branch has no location yet. Ask your admin to set it so you can punch.',
          actionLabel: isAdmin ? 'Set branch location' : null,
          onAction: isAdmin ? () => context.go('/app/branches') : null,
        ),
      );
    }
    return Center(
      child: EmptyState(
        icon: Icons.schedule_rounded,
        title: 'No shift assigned',
        message: isAdmin
            ? 'Assign a shift to this account before you can punch.'
            : 'You have no shift assigned. Ask your admin to assign one.',
        actionLabel: isAdmin ? 'Manage shifts' : null,
        onAction: isAdmin ? () => context.go('/app/shifts') : null,
      ),
    );
  }
}

/// A self-contained ticking clock that repaints ONLY itself once per second — so the rest
/// of the punch screen (and the embedded calendar panel on desktop) never repaints on the
/// tick. Counts up from the server-authoritative punch-in instant.
class _LiveWorkTimer extends StatefulWidget {
  const _LiveWorkTimer({
    required this.since,
    this.offset = Duration.zero,
    this.color = AppColors.success,
  });

  final DateTime since;
  final Duration
  offset; // subtracted from elapsed (e.g. the break already taken)
  final Color color;

  @override
  State<_LiveWorkTimer> createState() => _LiveWorkTimerState();
}

class _LiveWorkTimerState extends State<_LiveWorkTimer> {
  Timer? _ticker;

  @override
  void initState() {
    super.initState();
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _ticker?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    var d = DateTime.now().difference(widget.since) - widget.offset;
    if (d.isNegative) d = Duration.zero;
    final hh = d.inHours.toString();
    final mm = (d.inMinutes % 60).toString().padLeft(2, '0');
    final ss = (d.inSeconds % 60).toString().padLeft(2, '0');
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      crossAxisAlignment: CrossAxisAlignment.baseline,
      textBaseline: TextBaseline.alphabetic,
      children: [
        Text(
          '$hh:$mm',
          style: TextStyle(
            color: widget.color,
            fontSize: context.prominentValueSize,
            fontWeight: FontWeight.w800,
            letterSpacing: 0.5,
            height: 1,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
        const SizedBox(width: 2),
        Text(
          ':$ss',
          style: TextStyle(
            color: widget.color.withValues(alpha: 0.65),
            fontSize: context.sectionTitleSize,
            fontWeight: FontWeight.w700,
            height: 1.5,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
      ],
    );
  }
}
