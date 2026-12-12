import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/auto_refresh.dart';
import '../../core/date_format.dart';
import '../../core/responsive.dart';
import '../../core/snackbars.dart';
import '../../core/theme.dart';
import '../../models/call_log_entry.dart';
import '../../services/call_audio_player.dart';
import '../../services/call_log_api.dart';
import '../../widgets/app_button.dart';
import '../../widgets/app_chip.dart';
import '../../widgets/app_error_state.dart';
import '../../widgets/app_side_sheet.dart';
import '../../widgets/app_text_field.dart';
import '../../widgets/brand_loading_view.dart';
import '../../widgets/call_notes_sheet.dart';
import '../../widgets/empty_state.dart';

/// §7.7 · Day 94 — the per-customer Calls list on the customer-detail page. Lists synced
/// calls (duration + a play button for active recordings), streams a recording from a
/// short-TTL presigned R2 URL fetched on the play tap, downloads it, marks a call important
/// for manager review, and attaches a quick agent note. Lazy-loaded: the fetch fires only
/// when this tab is first built (NOT folded into the detail page's getDetail()).
class CallsTab extends StatefulWidget {
  const CallsTab({
    super.key,
    required this.customerId,
    this.api,
    this.audioFactory,
    this.nowOverride,
  });

  final String customerId;

  /// Test seam: an injected [CallLogApi] (else resolved from the provider tree).
  final CallLogApi? api;

  /// Test seam: a fixed "now" so the Day-98 Today/Yesterday day-header labels are deterministic
  /// in render tests (else the real clock). Only affects the relative label, never grouping.
  final DateTime? nowOverride;

  /// Test seam: builds the audio handle (else the real just_audio player). Lets widget
  /// tests inject a fake — the real plugin throws off-device and its streams never settle.
  final CallAudioHandle Function()? audioFactory;

  @override
  State<CallsTab> createState() => _CallsTabState();
}

class _CallsTabState extends State<CallsTab>
    with WidgetsBindingObserver, AutoRefreshMixin {
  final List<CallLogEntry> _calls = [];
  bool _loading = true;
  bool _refreshInFlight = false;
  bool _loadingMore = false;
  bool _autoLoadScheduled =
      false; // one pending auto-load at a time (footer rebuilds a lot)
  bool _loadMoreFailed = false;
  int _loadGeneration = 0;
  String? _error;
  bool _notMigrated = false;
  bool _hasMore = false;
  ({String before, String beforeId})? _cursor;

  // Single shared player → at most one recording plays at a time.
  CallAudioHandle? _player;
  StreamSubscription<CallPlayerState>? _stateSub;
  StreamSubscription<Duration>? _posSub;
  StreamSubscription<Duration?>? _durSub;
  String? _activeCallId; // the call whose recording is loaded in the player
  String? _urlLoadingCallId; // fetching a presigned URL for this call (spinner)
  String?
  _playerErrorCallId; // a play error on this call → show a message (and maybe reload)
  String _playerErrorText =
      'Playback session expired.'; // differentiated by error kind
  bool _playerErrorRecoverable =
      true; // false for config / gone — a Reload can't help
  CallPlayerState _playerState = CallPlayerState.idle;
  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;

  String?
  _flagBusyCallId; // a flag PATCH in flight → disable the toggle (pessimistic)

  CallLogApi get _api => widget.api ?? context.read<CallLogApi>();

  @override
  void initState() {
    super.initState();
    _load();
    startAutoRefresh();
  }

  @override
  void didUpdateWidget(covariant CallsTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.customerId == widget.customerId) return;
    _loadGeneration++;
    _calls.clear();
    _cursor = null;
    _hasMore = false;
    _loadingMore = false;
    _loadMoreFailed = false;
    _autoLoadScheduled = false;
    unawaited(_load());
  }

  @override
  void dispose() {
    stopAutoRefresh();
    _stateSub?.cancel();
    _posSub?.cancel();
    _durSub?.cancel();
    _player?.dispose();
    super.dispose();
  }

  @override
  String? get realtimeResource => 'calls';

  @override
  Future<void> onAutoRefresh() => _load(silent: true);

  // ── data ───────────────────────────────────────────────────────────────────
  Future<void> _load({bool silent = false}) async {
    if (silent && (_refreshInFlight || _loading)) return;
    final generation = ++_loadGeneration;
    _autoLoadScheduled = false;
    _loadingMore = false;
    if (silent) {
      _refreshInFlight = true;
    } else {
      setState(() {
        _loading = true;
        _error = null;
        _notMigrated = false;
      });
    }
    try {
      final page = await _api.fetchCalls(widget.customerId);
      if (!mounted || generation != _loadGeneration) return;
      setState(() {
        _calls
          ..clear()
          ..addAll(page.calls);
        _hasMore = page.hasMore;
        _cursor = page.nextCursor;
        _error = null;
        _notMigrated = false;
        _loading = false;
        _refreshInFlight = false;
        _loadMoreFailed = false;
      });
    } on DioException catch (e) {
      if (!mounted || generation != _loadGeneration) return;
      if (silent) {
        setState(() => _refreshInFlight = false);
        return;
      }
      setState(() {
        _loading = false;
        _refreshInFlight = false;
        if (_isNotMigrated(e)) {
          _notMigrated = true;
        } else {
          _error = _errText(e);
        }
      });
    } catch (_) {
      if (!mounted || generation != _loadGeneration) return;
      if (silent) {
        setState(() => _refreshInFlight = false);
        return;
      }
      setState(() {
        _loading = false;
        _refreshInFlight = false;
        _error = 'Could not load calls. Please try again.';
      });
    }
  }

  Future<void> _loadMore({bool manual = false}) async {
    _autoLoadScheduled =
        false; // latch consumed; a later footer rebuild may re-arm it
    if (_loadingMore || !_hasMore || _cursor == null) return;
    final generation = _loadGeneration;
    final requestedCursor = _cursor!;
    setState(() {
      _loadingMore = true;
      if (manual) _loadMoreFailed = false;
    });
    try {
      final page = await _api.fetchCalls(
        widget.customerId,
        before: requestedCursor.before,
        beforeId: requestedCursor.beforeId,
      );
      if (!mounted ||
          generation != _loadGeneration ||
          requestedCursor != _cursor) {
        return;
      }
      setState(() {
        final existing = _calls.map((call) => call.id).toSet();
        _calls.addAll(page.calls.where((call) => existing.add(call.id)));
        _hasMore = page.hasMore;
        _cursor = page.nextCursor;
        _loadingMore = false;
        _loadMoreFailed = false;
      });
    } catch (_) {
      if (!mounted || generation != _loadGeneration) return;
      setState(() {
        _loadingMore = false;
        _loadMoreFailed = true;
      });
      AppSnack.error(context, 'Could not load more calls.');
    }
  }

  bool _isNotMigrated(DioException e) {
    if (e.response?.statusCode != 503) return false;
    final data = e.response?.data;
    return data is Map && data['error'] == 'not_migrated';
  }

  String _errText(DioException e) {
    if (e.type == DioExceptionType.connectionError ||
        e.type == DioExceptionType.connectionTimeout) {
      return 'Could not reach the backend. Is the server running?';
    }
    return 'Could not load calls. Please try again.';
  }

  // ── audio playback ───────────────────────────────────────────────────────--
  CallAudioHandle _ensurePlayer() {
    final existing = _player;
    if (existing != null) return existing;
    final p = (widget.audioFactory ?? JustAudioCallPlayer.new)();
    _stateSub = p.stateStream.listen((s) {
      if (mounted) setState(() => _playerState = s);
    });
    _posSub = p.positionStream.listen((pos) {
      if (mounted) setState(() => _position = pos);
    });
    _durSub = p.durationStream.listen((dur) {
      if (mounted) setState(() => _duration = dur ?? Duration.zero);
    });
    _player = p;
    return p;
  }

  Future<void> _onPlayTapped(CallLogEntry call) async {
    final player = _ensurePlayer();
    // Active recording, mid-playback or paused → just toggle play/pause. A FINISHED recording is
    // deliberately EXCLUDED here: re-tapping it falls through to the reload path below, which
    // replays it from the start by reloading the source. (seek(0)+play() on an already-'ended'
    // <audio> element stays silent on web — re-tapping a completed clip would otherwise play
    // nothing.)
    if (_activeCallId == call.id &&
        _playerErrorCallId == null &&
        _playerState != CallPlayerState.completed) {
      if (_playerState == CallPlayerState.playing) {
        await player.pause();
      } else {
        unawaited(_playGuarded(player, call.id));
      }
      return;
    }
    // Switching recordings (or replaying a finished one): STOP the current one FIRST so two
    // recordings can't overlap (and the old session's stream events can't bleed into the new
    // call's state) AND the old source is fully cleared before the next loads — a plain pause()
    // leaves the previous clip loaded in the shared player and it can bleed into / resume on the
    // new tap (the next setUrl alone doesn't reliably evict it).
    await player.stop();
    if (!mounted) return;
    // Load a fresh presigned URL on the tap (never cached) and start this call.
    final target = call.id;
    setState(() {
      _urlLoadingCallId = target;
      _playerErrorCallId = null;
      _activeCallId = target;
      _position = Duration.zero;
      _duration = Duration.zero;
    });
    try {
      final url = await _api.fetchRecordingUrl(target);
      // A later tap may have switched the active call while this URL was in flight; if so,
      // this stale result must NOT clear the new call's spinner or start the wrong audio.
      if (!mounted || _activeCallId != target) return;
      await player.setUrl(url);
      if (!mounted || _activeCallId != target) return;
      setState(() => _urlLoadingCallId = null);
      unawaited(_playGuarded(player, target));
    } catch (e) {
      // Same guard on the error path: never stamp a stale error on a call the user moved off.
      if (!mounted || _activeCallId != target) return;
      final (message, recoverable) = _playbackError(e);
      setState(() {
        _urlLoadingCallId = null;
        _playerErrorCallId = target;
        _playerErrorText = message;
        _playerErrorRecoverable = recoverable;
      });
    }
  }

  Future<void> _playGuarded(CallAudioHandle player, String callId) async {
    try {
      await player.play();
    } catch (_) {
      if (!mounted || _activeCallId != callId) return;
      setState(() {
        _urlLoadingCallId = null;
        _playerErrorCallId = callId;
        _playerErrorText = 'Could not play this recording.';
        _playerErrorRecoverable = true;
      });
    }
  }

  /// Maps a recording-URL fetch failure to (message, isRecoverable). A 503
  /// storage_not_configured / not_migrated is an admin/config gap a Reload can't fix; a 404
  /// means the object is gone; a connection error is worth a retry; everything else is treated
  /// as a genuinely expired short-TTL URL — the only case the old code's blanket copy fit.
  (String, bool) _playbackError(Object e) {
    if (e is DioException) {
      final code = e.response?.statusCode;
      final data = e.response?.data;
      final err = data is Map ? data['error'] : null;
      if (code == 503 && err == 'storage_not_configured') {
        return (
          'Recording playback isn’t enabled for your workspace yet.',
          false,
        );
      }
      if (code == 503 && err == 'not_migrated') {
        return ('Call recording isn’t set up yet.', false);
      }
      if (code == 404) return ('This recording is no longer available.', false);
      if (e.type == DioExceptionType.connectionError ||
          e.type == DioExceptionType.connectionTimeout ||
          e.type == DioExceptionType.receiveTimeout) {
        return ('Couldn’t reach the server. Check your connection.', true);
      }
    }
    // On web, setUrl throws a PlatformException whose code IS the HTML MediaError code
    // (1 aborted · 2 network · 3 decode · 4 src/format unsupported). Recordings are transcoded to
    // MP3 server-side, so a failure here is almost always the browser or a blocked media request —
    // NOT the file. Surface the real code (so the cause is diagnosable) and keep Reload + Download,
    // instead of wrongly blaming the format and sending users to Download on a valid MP3.
    if (kIsWeb) {
      final code = e is PlatformException ? e.code : null;
      final detail = (code != null && code.isNotEmpty) ? ' (code $code)' : '';
      return (
        'Couldn’t play this recording in the browser$detail — try again, or download it.',
        true,
      );
    }
    return ('Playback session expired.', true);
  }

  // ── download ─────────────────────────────────────────────────────────────--
  Future<void> _download(CallLogEntry call) async {
    try {
      final url = await _api.fetchRecordingUrl(call.id, download: true);
      final ok = await launchUrl(
        Uri.parse(url),
        mode: LaunchMode.externalApplication,
      );
      if (!ok && mounted) {
        AppSnack.warning(context, 'Could not open the download.');
      }
    } catch (_) {
      if (mounted) {
        AppSnack.error(context, 'Could not download this recording.');
      }
    }
  }

  // ── flag (mark important) ──────────────────────────────────────────────────
  Future<void> _toggleFlag(CallLogEntry call) async {
    if (_flagBusyCallId == call.id) return;
    final next = !call.isImportant;
    setState(
      () => _flagBusyCallId = call.id,
    ); // pessimistic: disable until the 200 lands
    try {
      await _api.setImportant(call.id, next);
      if (!mounted) return;
      setState(() {
        _flagBusyCallId = null;
        final i = _calls.indexWhere((c) => c.id == call.id);
        if (i != -1) _calls[i] = _calls[i].copyWith(isImportant: next);
      });
      AppSnack.success(
        context,
        next ? 'Marked for review.' : 'Removed from review.',
      );
    } on DioException catch (e) {
      if (!mounted) return;
      setState(() => _flagBusyCallId = null);
      // Day 99 — a manager-set flag (or one with coaching feedback) can't be cleared by an
      // agent: surface it as a calm explanation, not an error toast that reads like a failure.
      final data = e.response?.data;
      if (e.response?.statusCode == 403 &&
          data is Map &&
          data['error'] == 'flag_protected') {
        AppSnack.warning(
          context,
          'A manager flagged this call for review — only a manager can remove it.',
        );
      } else {
        AppSnack.error(context, 'Could not update the flag.');
      }
    } catch (_) {
      if (!mounted) return;
      setState(() => _flagBusyCallId = null);
      AppSnack.error(context, 'Could not update the flag.');
    }
  }

  // Day 99 — open the call's notes (read-only for the agent) so manager coaching feedback is
  // actually readable. The sheet fetches live; no list reload needed on a read-only view.
  Future<void> _openNotes(CallLogEntry call) async {
    await showAppSideSheet<bool>(
      context,
      child: CallNotesSheet(api: _api, callId: call.id),
    );
  }

  // ── notes ──────────────────────────────────────────────────────────────────
  Future<void> _addNote(CallLogEntry call) async {
    final body = await showAppFormDialog<String>(
      context,
      child: const _NoteDialog(),
    );
    if (body == null || !mounted) return;
    try {
      // A FRESH idempotency key per save attempt: a transport retry dedupes, while a user
      // re-save after a failure is a new attempt (not blocked as a duplicate).
      final key = 'note-${call.id}-${DateTime.now().microsecondsSinceEpoch}';
      await _api.addNote(call.id, body, idempotencyKey: key);
      if (!mounted) return;
      setState(() {
        final i = _calls.indexWhere((c) => c.id == call.id);
        if (i != -1) {
          _calls[i] = _calls[i].copyWith(noteCount: _calls[i].noteCount + 1);
        }
      });
      AppSnack.success(context, 'Note saved.');
    } catch (_) {
      if (mounted) AppSnack.error(context, 'Could not save the note.');
    }
  }

  // ── build ──────────────────────────────────────────────────────────────────
  @override
  Widget build(BuildContext context) {
    if (_loading) return const BrandLoadingView();
    if (_error != null) return _errorView(_error!);
    if (_notMigrated) {
      return const EmptyState(
        icon: Icons.cloud_sync_outlined,
        title: 'Call recording isn’t set up yet',
        message:
            'This will light up once call recording is enabled for your workspace.',
      );
    }
    if (_calls.isEmpty) {
      return const EmptyState(
        title: 'No calls logged yet',
        message:
            'Calls sync automatically when the agent opens Anvatrix on their Android phone.',
      );
    }
    // Day 98 — derive the day-grouped rows FRESH from the live _calls every build (never a
    // cached field): _loadMore, flag and note mutations all reflow correctly, and a day that
    // straddles a page boundary collapses into ONE header with summed totals by construction.
    final istToday = _istNow();
    final rows = _groupedRows(_calls);
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView.separated(
        padding: const EdgeInsets.all(AppSpacing.xl),
        itemCount: rows.length + (_hasMore ? 1 : 0),
        // Suppress the gap AFTER a day header (it sits directly above its first call and carries
        // its own spacing). separatorBuilder is only called for in-range i, so rows[i] is always
        // a real row, never the trailing load-more footer.
        separatorBuilder: (context, i) => rows[i] is _DayHeader
            ? const SizedBox.shrink()
            : const SizedBox(height: AppSpacing.md),
        itemBuilder: (context, i) {
          if (i >= rows.length) return _loadMoreTile();
          final row = rows[i];
          return row is _DayHeader
              ? _dayHeaderTile(row, istToday)
              : _callTile(row as CallLogEntry);
        },
      ),
    );
  }

  // ── Day 98: client-side day-by-day grouping (IST) ───────────────────────────
  // Flatten the (occurred_at DESC) _calls into [_DayHeader, call, call, _DayHeader, …]. The
  // day key uses a FIXED IST offset off the absolute instant (occurredAt.toUtc()+5:30) — never
  // the device clock — so a call lands on the same IST day for every viewer regardless of TZ.
  List<Object> _groupedRows(List<CallLogEntry> calls) {
    final buckets =
        <DateTime, List<CallLogEntry>>{}; // insertion-ordered → DESC by day
    for (final c in calls) {
      final ist = c.occurredAt.toUtc().add(
        const Duration(hours: 5, minutes: 30),
      );
      final key = DateTime(ist.year, ist.month, ist.day);
      (buckets[key] ??= <CallLogEntry>[]).add(c);
    }
    final rows = <Object>[];
    buckets.forEach((day, dayCalls) {
      rows.add(_DayHeader(day, dayCalls));
      rows.addAll(dayCalls);
    });
    return rows;
  }

  // IST "today" (date-only). Overridable in tests for deterministic Today/Yesterday labels.
  DateTime _istNow() {
    final base = (widget.nowOverride ?? DateTime.now()).toUtc().add(
      const Duration(hours: 5, minutes: 30),
    );
    return DateTime(base.year, base.month, base.day);
  }

  bool _sameYmd(DateTime a, DateTime b) =>
      a.year == b.year && a.month == b.month && a.day == b.day;

  String _dayLabel(DateTime istDay, DateTime istToday) {
    if (_sameYmd(istDay, istToday)) return 'Today';
    if (_sameYmd(istDay, istToday.subtract(const Duration(days: 1)))) {
      return 'Yesterday';
    }
    return formatDate(istDay); // canonical dd-MMM-yyyy
  }

  // '{N} calls · {M} min talk time' — talk time over ANSWERED calls only and only when ≥1 min;
  // a missed-only day reads '{N} missed' (never the confusing '0 min talk time').
  String _daySummary(_DayHeader h) {
    if (h.isAllMissed) return h.total == 1 ? '1 missed' : '${h.total} missed';
    final calls = h.total == 1 ? '1 call' : '${h.total} calls';
    return h.talkMinutes >= 1
        ? '$calls · ${h.talkMinutes} min talk time'
        : calls;
  }

  Widget _dayHeaderTile(_DayHeader h, DateTime istToday) {
    final colors = context.colors;
    final label = _dayLabel(h.day, istToday);
    final summary = _daySummary(h);
    return Semantics(
      header: true,
      label: 'Calls on $label: $summary',
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final day = Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: colors.textPrimary,
                fontWeight: FontWeight.w800,
                fontSize: 13,
              ),
            );
            final stats = Text(
              summary,
              maxLines: constraints.maxWidth < 520 ? 2 : 1,
              overflow: TextOverflow.ellipsis,
              textAlign: constraints.maxWidth < 520
                  ? TextAlign.left
                  : TextAlign.right,
              style: TextStyle(
                color: colors.textSecondary,
                fontWeight: FontWeight.w600,
                fontSize: 12,
              ),
            );
            if (constraints.maxWidth < 520) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Flexible(child: day),
                      const SizedBox(width: AppSpacing.md),
                      Expanded(
                        child: Container(height: 1, color: colors.softBorder),
                      ),
                    ],
                  ),
                  const SizedBox(height: AppSpacing.xs),
                  stats,
                ],
              );
            }
            return Row(
              children: [
                Flexible(child: day),
                const SizedBox(width: AppSpacing.md),
                Expanded(child: Container(height: 1, color: colors.softBorder)),
                const SizedBox(width: AppSpacing.md),
                Flexible(child: stats),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _loadMoreTile() {
    // Auto-trigger the next page when this footer scrolls into view, with a manual fallback.
    // One-shot latch: the footer rebuilds on ANY setState (a flag PATCH, an audio position
    // tick), and each rebuild would otherwise schedule another post-frame _loadMore() — two
    // in the same frame both see _loadingMore=false and fire a DUPLICATE page fetch (duplicate
    // rows + a skipped page as the cursor advances twice). Arm at most one pending auto-load;
    // _loadMore clears the latch when it runs so continuous scrolling still pages through.
    if (!_loadingMore &&
        !_loadMoreFailed &&
        !_autoLoadScheduled &&
        _hasMore &&
        _cursor != null) {
      _autoLoadScheduled = true;
      WidgetsBinding.instance.addPostFrameCallback((_) => _loadMore());
    }
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.lg),
      child: Center(
        child: _loadingMore
            ? const SizedBox(
                width: 22,
                height: 22,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : AppButton(
                label: _loadMoreFailed
                    ? 'Retry older calls'
                    : 'Load older calls',
                icon: Icons.refresh_rounded,
                variant: AppButtonVariant.tertiary,
                keepLabelOnMobile: true,
                onPressed: () => _loadMore(manual: true),
              ),
      ),
    );
  }

  Widget _errorView(String message) {
    return AppErrorState(message: message, onRetry: _load);
  }

  Widget _callTile(CallLogEntry call) {
    final colors = context.colors;
    final isActive = _activeCallId == call.id;
    final stateLabel = _recordingStateLabel(call);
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
          Row(
            children: [
              Icon(
                _typeIcon(call.callType),
                size: 20,
                color: _typeColor(call.callType, colors),
              ),
              const SizedBox(width: AppSpacing.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Wrap(
                      spacing: AppSpacing.sm,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(
                          _typeLabel(call.callType),
                          style: TextStyle(
                            color: colors.textPrimary,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        if (call.durationSeconds > 0) ...[
                          _durationChip(call.durationSeconds),
                        ],
                      ],
                    ),
                    const SizedBox(height: 2),
                    Text(
                      _fmtDateTime(call.occurredAt),
                      style: TextStyle(
                        color: colors.textSecondary,
                        fontSize: 12.5,
                      ),
                    ),
                    if (_agentIdentity(call) case final identity?) ...[
                      const SizedBox(height: 2),
                      Text(
                        identity,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: colors.textSecondary,
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              // Mark-important toggle (pessimistic: disabled while the PATCH is in flight).
              IconButton(
                tooltip: call.isImportant
                    ? 'Remove from review'
                    : 'Mark important',
                onPressed: _flagBusyCallId == call.id
                    ? null
                    : () => _toggleFlag(call),
                icon: Icon(
                  call.isImportant
                      ? Icons.star_rounded
                      : Icons.star_border_rounded,
                  color: call.isImportant
                      ? AppColors.warning
                      : colors.textSecondary,
                ),
              ),
              _overflowMenu(call),
            ],
          ),
          // Day 99 — the note count is now TAPPABLE: it opens the notes reader so the agent can
          // actually READ a manager's coaching feedback (the reader fetches live, so even a
          // stale cached count still shows the real notes).
          if (call.noteCount > 0)
            Padding(
              padding: const EdgeInsets.only(top: 4, left: 32),
              child: InkWell(
                onTap: () => _openNotes(call),
                borderRadius: BorderRadius.circular(AppRadius.sm),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 2),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.sticky_note_2_outlined,
                        size: 14,
                        color: AppColors.primary,
                      ),
                      const SizedBox(width: 4),
                      Text(
                        '${call.noteCount} note${call.noteCount == 1 ? '' : 's'}',
                        style: const TextStyle(
                          color: AppColors.primary,
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          // Recording area: the player (active recordings) OR a differentiated, non-broken
          // state label — never a dead play button.
          if (call.hasPlayableRecording) ...[
            const SizedBox(height: AppSpacing.sm),
            _playerRow(call, isActive),
            _disclosureChip(call),
          ] else if (stateLabel != null) ...[
            const SizedBox(height: AppSpacing.sm),
            Padding(
              padding: const EdgeInsets.only(left: 32),
              child: Text(
                stateLabel,
                style: TextStyle(
                  color: colors.textSecondary,
                  fontSize: 12.5,
                  fontStyle: FontStyle.italic,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _overflowMenu(CallLogEntry call) {
    return PopupMenuButton<String>(
      tooltip: 'More',
      icon: Icon(Icons.more_vert, color: context.colors.textSecondary),
      onSelected: (v) {
        if (v == 'download') _download(call);
        if (v == 'note') _addNote(call);
      },
      itemBuilder: (_) => [
        if (call.hasPlayableRecording)
          const PopupMenuItem(
            value: 'download',
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.download_outlined, size: 18),
                SizedBox(width: AppSpacing.sm),
                // Flexible so the label ellipsizes (never overflows) while the menu
                // width animates open.
                Flexible(
                  child: Text(
                    'Download recording',
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
          ),
        const PopupMenuItem(
          value: 'note',
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.sticky_note_2_outlined, size: 18),
              SizedBox(width: AppSpacing.sm),
              Flexible(
                child: Text('Add note', overflow: TextOverflow.ellipsis),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _playerRow(CallLogEntry call, bool isActive) {
    final colors = context.colors;
    if (_playerErrorCallId == call.id) {
      return Padding(
        padding: const EdgeInsets.only(left: 32, top: 4),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final errorMessage = Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Padding(
                  padding: EdgeInsets.only(top: 1),
                  child: Icon(
                    Icons.error_outline,
                    size: 16,
                    color: AppColors.error,
                  ),
                ),
                const SizedBox(width: AppSpacing.sm),
                Expanded(
                  child: Text(
                    _playerErrorText,
                    style: TextStyle(color: AppColors.errorInk, fontSize: 12.5),
                  ),
                ),
              ],
            );
            if (constraints.maxWidth < 520) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  errorMessage,
                  const SizedBox(height: AppSpacing.xs),
                  Align(
                    alignment: Alignment.centerRight,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (_playerErrorRecoverable)
                          IconButton(
                            tooltip: 'Reload recording',
                            onPressed: () => _onPlayTapped(call),
                            icon: const Icon(Icons.refresh_rounded, size: 20),
                          ),
                        IconButton(
                          tooltip: 'Download recording',
                          onPressed: () => _download(call),
                          icon: const Icon(Icons.download_outlined, size: 20),
                        ),
                      ],
                    ),
                  ),
                ],
              );
            }
            return Row(
              children: [
                Expanded(child: errorMessage),
                if (_playerErrorRecoverable)
                  TextButton(
                    onPressed: () => _onPlayTapped(call),
                    child: const Text('Reload'),
                  ),
                TextButton(
                  onPressed: () => _download(call),
                  child: const Text('Download'),
                ),
              ],
            );
          },
        ),
      );
    }

    final loadingUrl = _urlLoadingCallId == call.id;
    final playing = isActive && _playerState == CallPlayerState.playing;
    final buffering = isActive && _playerState == CallPlayerState.loading;
    final durMs = isActive
        ? _duration.inMilliseconds
        : (call.recording?.durationMs ?? 0);
    final posMs = isActive
        ? _position.inMilliseconds.clamp(0, durMs == 0 ? 0 : durMs)
        : 0;

    return Row(
      children: [
        IconButton(
          tooltip: playing ? 'Pause' : 'Play',
          onPressed: (loadingUrl || buffering)
              ? null
              : () => _onPlayTapped(call),
          icon: (loadingUrl || buffering)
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
                  ? (v) => _player?.seek(Duration(milliseconds: v.round()))
                  : null,
            ),
          ),
        ),
        const SizedBox(width: AppSpacing.sm),
        Text(
          isActive && durMs > 0
              ? '${_fmtClock(Duration(milliseconds: posMs))} / ${_fmtClock(Duration(milliseconds: durMs))}'
              : _fmtDurationSeconds(
                  ((call.recording?.durationMs ?? 0) / 1000).round(),
                ),
          style: TextStyle(
            color: colors.textSecondary,
            fontSize: 12,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
      ],
    );
  }

  Widget _disclosureChip(CallLogEntry call) {
    final r = call.recording;
    if (r == null || !r.disclosureRequired) return const SizedBox.shrink();
    final accepted = r.disclosureAcceptedAt != null;
    final color = accepted ? AppColors.success : AppColors.warning;
    return Padding(
      padding: const EdgeInsets.only(left: 32, top: 4),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            accepted ? Icons.verified_user_outlined : Icons.gpp_maybe_outlined,
            size: 14,
            color: color,
          ),
          const SizedBox(width: 4),
          Text(
            accepted ? 'Disclosure recorded' : 'Disclosure not recorded',
            style: TextStyle(
              color: color,
              fontSize: 11.5,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }

  // Duration pill = the shared neutral AppChip, dense (secondary metadata row —
  // §1.2 chip system, no local pill containers).
  Widget _durationChip(int seconds) =>
      AppChip(label: _fmtDurationSeconds(seconds), dense: true);

  // ── small helpers ────────────────────────────────────────────────────────--
  String? _recordingStateLabel(CallLogEntry call) {
    final r = call.recording;
    if (r == null) {
      return switch (call.callType) {
        CallType.incoming || CallType.outgoing => 'No recording',
        CallType.missed => 'No recording (missed call)',
        CallType.rejected => 'No recording (rejected call)',
        CallType.blocked => 'No recording (blocked call)',
        CallType.voicemail => 'No recording (voicemail)',
        CallType.unknown => 'No recording (unknown type)',
      };
    }
    switch (r.status) {
      case 'active':
        return null; // the player is shown instead
      case 'pending':
        return 'Upload pending…';
      case 'failed':
        return 'Recording unavailable';
      case 'deleted':
        return 'Recording expired';
      default:
        return 'No recording';
    }
  }

  IconData _typeIcon(CallType t) => switch (t) {
    CallType.incoming => Icons.call_received_rounded,
    CallType.outgoing => Icons.call_made_rounded,
    CallType.missed => Icons.call_missed_rounded,
    CallType.rejected => Icons.phone_disabled_rounded,
    CallType.blocked => Icons.block_rounded,
    CallType.voicemail => Icons.voicemail_rounded,
    CallType.unknown => Icons.help_outline_rounded,
  };

  Color _typeColor(CallType t, AppPalette colors) => switch (t) {
    CallType.incoming => AppColors.success,
    CallType.outgoing => AppColors.primary,
    CallType.missed => AppColors.error,
    CallType.rejected => AppColors.warning,
    CallType.blocked => colors.textSecondary,
    CallType.voicemail => AppColors.accentViolet,
    CallType.unknown => colors.textSecondary,
  };

  String _typeLabel(CallType t) => switch (t) {
    CallType.incoming => 'Incoming call',
    CallType.outgoing => 'Outgoing call',
    CallType.missed => 'Missed call',
    CallType.rejected => 'Rejected call',
    CallType.blocked => 'Blocked call',
    CallType.voicemail => 'Voicemail',
    CallType.unknown => 'Unknown call type',
  };

  String _fmtDateTime(DateTime d) => formatDateTime(d);

  String? _agentIdentity(CallLogEntry call) {
    final parts = <String>[
      ?call.agentEmpCode,
      ?call.agentName,
      ?call.agentBranchName,
    ];
    return parts.isEmpty ? null : parts.join(' · ');
  }

  static String _fmtDurationSeconds(int seconds) {
    final m = seconds ~/ 60;
    final s = seconds % 60;
    return '$m:${s.toString().padLeft(2, '0')}';
  }

  static String _fmtClock(Duration d) {
    final m = d.inMinutes;
    final s = d.inSeconds % 60;
    return '$m:${s.toString().padLeft(2, '0')}';
  }
}

/// Day 98 — a per-IST-day section header in the Calls list. Computes its summary over THAT
/// day's calls: talk time counts ANSWERED (incoming/outgoing) calls only, so a 0-second missed
/// call never dilutes it; a missed-only day reports "{N} missed" instead of "0 min talk time".
class _DayHeader {
  _DayHeader(this.day, List<CallLogEntry> calls) : total = calls.length {
    for (final c in calls) {
      if (c.callType == CallType.missed) {
        _missed++;
      } else if (c.callType == CallType.incoming ||
          c.callType == CallType.outgoing) {
        _answeredSeconds += c.durationSeconds;
      }
    }
  }

  /// The IST calendar day (midnight, date-only) this header labels.
  final DateTime day;
  final int total;
  int _missed = 0;
  int _answeredSeconds = 0;

  int get talkMinutes => _answeredSeconds ~/ 60;
  bool get isAllMissed => total > 0 && total == _missed;
}

/// Compact centered dialog for a quick agent note: one multi-line field, a live char
/// counter, Save disabled until the trimmed text is non-empty. Returns the trimmed body
/// (or null on cancel) via [Navigator.pop]. The caller does the pessimistic POST.
class _NoteDialog extends StatefulWidget {
  const _NoteDialog();

  @override
  State<_NoteDialog> createState() => _NoteDialogState();
}

class _NoteDialogState extends State<_NoteDialog> {
  static const _maxLen = 2000;
  final _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final trimmed = _controller.text.trim();
    final canSave = trimmed.isNotEmpty;
    return Padding(
      padding: const EdgeInsets.all(AppSpacing.xl),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Flexible(
            fit: FlexFit.loose,
            child: SingleChildScrollView(
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    'Add a note',
                    style: TextStyle(
                      color: colors.textPrimary,
                      fontSize: context.sectionTitleSize,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  const SizedBox(height: AppSpacing.lg),
                  AppTextField(
                    controller: _controller,
                    label: 'Note',
                    hint: 'e.g. Customer wants a callback after 6pm',
                    maxLines: 4,
                    alignLabelWithHint: true,
                    autofocus: true,
                    inputFormatters: [
                      LengthLimitingTextInputFormatter(_maxLen),
                    ],
                    onChanged: (_) => setState(() {}),
                  ),
                  const SizedBox(height: 6),
                  Align(
                    alignment: Alignment.centerRight,
                    child: Text(
                      '${_controller.text.characters.length}/$_maxLen',
                      style: TextStyle(
                        color: colors.textSecondary,
                        fontSize: 11.5,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: AppSpacing.lg),
          Row(
            children: [
              Expanded(
                child: AppButton(
                  label: 'Cancel',
                  variant: AppButtonVariant.secondary,
                  keepLabelOnMobile: true,
                  onPressed: () => Navigator.of(context).pop(),
                ),
              ),
              const SizedBox(width: AppSpacing.md),
              Expanded(
                child: AppButton(
                  label: 'Save',
                  icon: Icons.check_rounded,
                  keepLabelOnMobile: true,
                  onPressed: canSave
                      ? () => Navigator.of(context).pop(trimmed)
                      : null,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
