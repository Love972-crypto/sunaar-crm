import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/call_log_entry.dart';
import 'package:anvatrix_crm/pages/app/calls_tab.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/call_audio_player.dart';
import 'package:anvatrix_crm/services/call_log_api.dart';
import 'package:anvatrix_crm/services/realtime_service.dart';
import 'package:anvatrix_crm/state/app_state.dart';

// §7.7 Day 94 — the customer-detail Calls tab: list + differentiated recording states, the
// empty / not-migrated states, status='active'-only playback (URL fetched on tap via a FAKE
// audio handle — the real plugin throws off-device), the mark-important toggle and the
// note dialog. Timed pump() (NOT pumpAndSettle) — the player/snackbar run live tickers.

class _DummyClient extends ApiClient {
  _DummyClient() : super(AppState());
}

class _FakeCallLogApi extends CallLogApi {
  _FakeCallLogApi({required this.page, this.notMigrated = false})
    : super(_DummyClient());

  final CallLogPage page;
  final bool notMigrated;
  int fetchCallsCount = 0;
  int addNoteCalls = 0;
  int setImportantCalls = 0;
  bool? lastImportant;
  int recordingUrlCalls = 0;
  DioException?
  urlError; // when set, fetchRecordingUrl throws it (BUG-3 error differentiation)

  DioException _dio(int code, Object data) => DioException(
    requestOptions: RequestOptions(path: '/v1/calls'),
    response: Response(
      requestOptions: RequestOptions(path: '/v1/calls'),
      statusCode: code,
      data: data,
    ),
  );

  @override
  Future<CallLogPage> fetchCalls(
    String customerId, {
    String? before,
    String? beforeId,
  }) async {
    fetchCallsCount += 1;
    if (notMigrated) throw _dio(503, {'error': 'not_migrated'});
    return page;
  }

  @override
  Future<String> fetchRecordingUrl(
    String callId, {
    bool download = false,
  }) async {
    recordingUrlCalls += 1;
    final err = urlError;
    if (err != null) throw err;
    return 'https://example.test/rec-$callId.mp3';
  }

  @override
  Future<List<CallNote>> fetchNotes(String callId) async => const [];

  @override
  Future<CallNote> addNote(
    String callId,
    String body, {
    String? idempotencyKey,
  }) async {
    addNoteCalls += 1;
    return CallNote(id: 'n1', body: body, createdAt: DateTime(2026));
  }

  @override
  Future<void> setImportant(String callId, bool isImportant) async {
    setImportantCalls += 1;
    lastImportant = isImportant;
  }
}

/// Controllable fake so play() deterministically flips state to playing.
class _FakeAudio implements CallAudioHandle {
  final _state = StreamController<CallPlayerState>.broadcast();
  final _pos = StreamController<Duration>.broadcast();
  final _dur = StreamController<Duration?>.broadcast();
  bool setUrlCalled = false;
  String? lastUrl;

  @override
  Stream<CallPlayerState> get stateStream => _state.stream;
  @override
  Stream<Duration> get positionStream => _pos.stream;
  @override
  Stream<Duration?> get durationStream => _dur.stream;

  @override
  Future<void> setUrl(String url) async {
    setUrlCalled = true;
    lastUrl = url;
    _dur.add(const Duration(seconds: 120));
  }

  @override
  Future<void> setFilePath(String path) async {
    setUrlCalled = true;
    lastUrl = path;
    _dur.add(const Duration(seconds: 120));
  }

  @override
  Future<void> play() async => _state.add(CallPlayerState.playing);
  @override
  Future<void> pause() async => _state.add(CallPlayerState.paused);
  @override
  Future<void> seek(Duration position) async {}
  @override
  Future<void> stop() async {}
  @override
  Future<void> dispose() async {
    await _state.close();
    await _pos.close();
    await _dur.close();
  }
}

class _FailPlayAudio extends _FakeAudio {
  @override
  Future<void> play() async => throw StateError('decoder failed');
}

/// Controllable URL fetch so two play taps can be interleaved deterministically (BUG-2 race):
/// each fetchRecordingUrl returns a Completer the test resolves in whatever order it wants.
class _RaceCallLogApi extends CallLogApi {
  _RaceCallLogApi({required this.page}) : super(_DummyClient());

  final CallLogPage page;
  final gates = <String, Completer<String>>{};

  @override
  Future<CallLogPage> fetchCalls(
    String customerId, {
    String? before,
    String? beforeId,
  }) async => page;

  @override
  Future<String> fetchRecordingUrl(String callId, {bool download = false}) {
    final c = Completer<String>();
    gates[callId] = c;
    return c.future;
  }

  @override
  Future<List<CallNote>> fetchNotes(String callId) async => const [];
  @override
  Future<CallNote> addNote(
    String callId,
    String body, {
    String? idempotencyKey,
  }) async => CallNote(id: 'n', body: body, createdAt: DateTime(2026));
  @override
  Future<void> setImportant(String callId, bool isImportant) async {}
}

CallLogEntry _call({
  required String id,
  CallType type = CallType.outgoing,
  int dur = 90,
  bool important = false,
  int notes = 0,
  String? recStatus, // null → no recording row
  DateTime?
  at, // Day-98 grouping: pass a UTC instant for TZ-independent IST-day tests
  String? agentName,
  String? agentEmpCode,
  String? agentBranchName,
}) => CallLogEntry(
  id: id,
  callType: type,
  occurredAt:
      at ??
      DateTime.utc(2026, 6, 18, 9, 34), // 15:04 IST — TZ-independent default
  durationSeconds: dur,
  isImportant: important,
  noteCount: notes,
  agentName: agentName,
  agentEmpCode: agentEmpCode,
  agentBranchName: agentBranchName,
  recording: recStatus == null
      ? null
      : CallRecordingInfo(status: recStatus, durationMs: 120000),
);

/// Day 98 — serves page1 on the first fetch (before==null) and page2 on load-more.
class _PagedCallLogApi extends CallLogApi {
  _PagedCallLogApi({required this.page1, required this.page2})
    : super(_DummyClient());

  final CallLogPage page1;
  final CallLogPage page2;

  @override
  Future<CallLogPage> fetchCalls(
    String customerId, {
    String? before,
    String? beforeId,
  }) async => before == null ? page1 : page2;
  @override
  Future<String> fetchRecordingUrl(
    String callId, {
    bool download = false,
  }) async => 'u';
  @override
  Future<List<CallNote>> fetchNotes(String callId) async => const [];
  @override
  Future<CallNote> addNote(
    String callId,
    String body, {
    String? idempotencyKey,
  }) async => CallNote(id: 'n', body: body, createdAt: DateTime(2026));
  @override
  Future<void> setImportant(String callId, bool isImportant) async {}
}

class _FailingPagedCallLogApi extends CallLogApi {
  _FailingPagedCallLogApi({required this.page1}) : super(_DummyClient());

  final CallLogPage page1;
  int fetchCount = 0;

  @override
  Future<CallLogPage> fetchCalls(
    String customerId, {
    String? before,
    String? beforeId,
  }) async {
    fetchCount++;
    if (before == null) return page1;
    throw StateError('offline');
  }

  @override
  Future<String> fetchRecordingUrl(
    String callId, {
    bool download = false,
  }) async => 'u';
  @override
  Future<List<CallNote>> fetchNotes(String callId) async => const [];
  @override
  Future<CallNote> addNote(
    String callId,
    String body, {
    String? idempotencyKey,
  }) async => CallNote(id: 'n', body: body, createdAt: DateTime(2026));
  @override
  Future<void> setImportant(String callId, bool isImportant) async {}
}

Widget _wrap(
  CallLogApi api, {
  CallAudioHandle Function()? audio,
  DateTime? nowOverride,
  ThemeMode themeMode = ThemeMode.light,
}) {
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<AppState>.value(value: AppState()),
      Provider<CallLogApi>.value(value: api),
    ],
    child: MaterialApp(
      theme: buildAppTheme(),
      darkTheme: buildDarkTheme(),
      themeMode: themeMode,
      home: Scaffold(
        body: CallsTab(
          customerId: 'c1',
          api: api,
          audioFactory: audio,
          nowOverride: nowOverride,
        ),
      ),
    ),
  );
}

void _size(WidgetTester t, double w, double h) {
  t.view.physicalSize = Size(w, h);
  t.view.devicePixelRatio = 1.0;
  addTearDown(() {
    t.view.resetPhysicalSize();
    t.view.resetDevicePixelRatio();
  });
}

void main() {
  testWidgets('list renders duration + differentiated recording states', (
    t,
  ) async {
    _size(t, 900, 1600);
    final api = _FakeCallLogApi(
      page: CallLogPage(
        calls: [
          _call(
            id: 'a',
            type: CallType.outgoing,
            dur: 125,
            recStatus: 'active',
          ),
          _call(
            id: 'p',
            type: CallType.incoming,
            dur: 60,
            recStatus: 'pending',
          ),
          _call(id: 'm', type: CallType.missed, dur: 0),
        ],
        hasMore: false,
      ),
    );
    await t.pumpWidget(_wrap(api));
    await t.pump();
    await t.pump(const Duration(milliseconds: 50));

    expect(find.text('Incoming call'), findsOneWidget);
    expect(find.text('Outgoing call'), findsOneWidget);
    expect(find.text('Missed call'), findsOneWidget);
    expect(find.text('2:05'), findsWidgets); // 125s duration chip
    // active → a player (play button); pending/missed → differentiated labels, NO player.
    expect(find.byIcon(Icons.play_circle_fill), findsOneWidget);
    expect(find.text('Upload pending…'), findsOneWidget);
    expect(find.text('No recording (missed call)'), findsOneWidget);
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox());
  });

  for (final mode in const [ThemeMode.light, ThemeMode.dark]) {
    for (final width in const [320.0, 360.0, 390.0]) {
      testWidgets(
        'active and pending recording rows fit ${width.toInt()}x640 in ${mode.name}',
        (t) async {
          _size(t, width, 640);
          final api = _FakeCallLogApi(
            page: CallLogPage(
              calls: [
                _call(
                  id: 'active',
                  type: CallType.outgoing,
                  dur: 125,
                  recStatus: 'active',
                ),
                _call(
                  id: 'pending',
                  type: CallType.incoming,
                  dur: 60,
                  recStatus: 'pending',
                ),
              ],
              hasMore: false,
            ),
          );
          await t.pumpWidget(
            _wrap(api, themeMode: mode, nowOverride: DateTime.utc(2026, 7, 12)),
          );
          await t.pump();
          await t.pump(const Duration(milliseconds: 80));

          expect(find.text('2 calls · 3 min talk time'), findsOneWidget);
          expect(find.byIcon(Icons.play_circle_fill), findsOneWidget);
          expect(find.text('Upload pending…'), findsOneWidget);
          expect(t.takeException(), isNull);
          await t.pumpWidget(const SizedBox());
        },
      );
    }
  }

  testWidgets('320px recording error keeps compact recovery actions', (
    t,
  ) async {
    _size(t, 320, 640);
    final api =
        _FakeCallLogApi(
            page: CallLogPage(
              calls: [_call(id: 'active', recStatus: 'active')],
              hasMore: false,
            ),
          )
          ..urlError = DioException(
            requestOptions: RequestOptions(path: '/url'),
            type: DioExceptionType.connectionError,
          );
    await t.pumpWidget(_wrap(api, audio: _FakeAudio.new));
    await t.pump();
    await t.pump(const Duration(milliseconds: 80));
    await t.tap(find.byIcon(Icons.play_circle_fill));
    await t.pump();
    await t.pump(const Duration(milliseconds: 80));

    expect(
      find.text('Couldn’t reach the server. Check your connection.'),
      findsOneWidget,
    );
    expect(find.byTooltip('Reload recording'), findsOneWidget);
    expect(find.byTooltip('Download recording'), findsOneWidget);
    expect(find.text('Reload'), findsNothing);
    expect(find.text('Download'), findsNothing);
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets(
    'realtime calls push refreshes the customer Calls tab without manual pull',
    (t) async {
      _size(t, 900, 1600);
      final api = _FakeCallLogApi(
        page: CallLogPage(
          calls: [
            _call(
              id: 'a',
              type: CallType.outgoing,
              dur: 90,
              recStatus: 'active',
            ),
          ],
          hasMore: false,
        ),
      );
      await t.pumpWidget(_wrap(api));
      await t.pump();
      await t.pump(const Duration(milliseconds: 50));
      final before = api.fetchCallsCount;

      RealtimeService.instance.debugEmit('calls');
      await t.pump();
      await t.pump(const Duration(milliseconds: 50));

      expect(api.fetchCallsCount, greaterThan(before));
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
    },
  );

  // ── Day 98 — day-by-day grouping ──────────────────────────────────────────
  testWidgets('Day 98: groups calls into per-IST-day headers with summaries', (
    t,
  ) async {
    _size(t, 900, 1600);
    final api = _FakeCallLogApi(
      page: CallLogPage(
        calls: [
          _call(
            id: 'a',
            at: DateTime.utc(2026, 6, 18, 7, 0),
            dur: 120,
          ), // 18 Jun IST
          _call(
            id: 'b',
            at: DateTime.utc(2026, 6, 18, 6, 0),
            dur: 120,
          ), // 18 Jun IST
          _call(
            id: 'c',
            at: DateTime.utc(2026, 6, 17, 6, 0),
            dur: 60,
          ), //  17 Jun IST
        ],
        hasMore: false,
      ),
    );
    await t.pumpWidget(
      _wrap(api, nowOverride: DateTime.utc(2026, 6, 20, 6, 0)),
    );
    await t.pump();
    await t.pump(const Duration(milliseconds: 50));
    expect(find.text('18-Jun-2026'), findsOneWidget); // canonical dd-MMM-yyyy
    expect(find.text('17-Jun-2026'), findsOneWidget);
    expect(find.text('2 calls · 4 min talk time'), findsOneWidget); // 2×120s
    expect(find.text('1 call · 1 min talk time'), findsOneWidget); //  60s
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets(
    'Day 98: a missed-only day shows "{N} missed", never "0 min talk time"',
    (t) async {
      _size(t, 900, 1600);
      final api = _FakeCallLogApi(
        page: CallLogPage(
          calls: [
            _call(
              id: 'm1',
              at: DateTime.utc(2026, 6, 18, 6, 0),
              type: CallType.missed,
              dur: 0,
            ),
            _call(
              id: 'm2',
              at: DateTime.utc(2026, 6, 18, 7, 0),
              type: CallType.missed,
              dur: 0,
            ),
          ],
          hasMore: false,
        ),
      );
      await t.pumpWidget(
        _wrap(api, nowOverride: DateTime.utc(2026, 6, 20, 6, 0)),
      );
      await t.pump();
      await t.pump(const Duration(milliseconds: 50));
      expect(find.text('2 missed'), findsOneWidget);
      expect(find.textContaining('talk time'), findsNothing);
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'Day 98: Today / Yesterday labels via the injected IST reference now',
    (t) async {
      _size(t, 900, 1600);
      final api = _FakeCallLogApi(
        page: CallLogPage(
          calls: [
            _call(
              id: 't',
              at: DateTime.utc(2026, 6, 20, 6, 0),
            ), // 11:30 IST 20 Jun → Today
            _call(id: 'y', at: DateTime.utc(2026, 6, 19, 6, 0)), // → Yesterday
          ],
          hasMore: false,
        ),
      );
      await t.pumpWidget(
        _wrap(api, nowOverride: DateTime.utc(2026, 6, 20, 9, 0)),
      ); // 14:30 IST 20 Jun
      await t.pump();
      await t.pump(const Duration(milliseconds: 50));
      expect(find.text('Today'), findsOneWidget);
      expect(find.text('Yesterday'), findsOneWidget);
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
    },
  );

  testWidgets('Day 98: a day straddling a page boundary merges into ONE header', (
    t,
  ) async {
    _size(t, 900, 1600);
    final api = _PagedCallLogApi(
      page1: CallLogPage(
        calls: [
          _call(id: 'a', at: DateTime.utc(2026, 6, 18, 8, 0), dur: 120),
          _call(id: 'b', at: DateTime.utc(2026, 6, 18, 7, 0), dur: 120),
        ],
        hasMore: true,
        nextCursor: (before: '2026-06-18T07:00:00Z', beforeId: 'b'),
      ),
      page2: CallLogPage(
        calls: [_call(id: 'c', at: DateTime.utc(2026, 6, 18, 6, 0), dur: 120)],
        hasMore: false,
      ),
    );
    await t.pumpWidget(
      _wrap(api, nowOverride: DateTime.utc(2026, 6, 20, 6, 0)),
    );
    await t.pump(); // initial load (page1)
    await t.pump(
      const Duration(milliseconds: 50),
    ); // footer schedules auto-load
    await t.pump(const Duration(milliseconds: 50)); // page2 loads + merges
    await t.pump(const Duration(milliseconds: 50));
    // Exactly ONE 18-Jun header, totals summed across both pages (3×120s = 6 min).
    expect(find.text('18-Jun-2026'), findsOneWidget); // canonical dd-MMM-yyyy
    expect(find.text('3 calls · 6 min talk time'), findsOneWidget);
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('empty list → "No calls logged yet"', (t) async {
    _size(t, 900, 1600);
    final api = _FakeCallLogApi(
      page: const CallLogPage(calls: [], hasMore: false),
    );
    await t.pumpWidget(_wrap(api));
    await t.pump();
    await t.pump(const Duration(milliseconds: 50));
    expect(find.text('No calls logged yet'), findsOneWidget);
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('not_migrated (503) → friendly not-set-up state, not an error', (
    t,
  ) async {
    _size(t, 900, 1600);
    final api = _FakeCallLogApi(
      page: const CallLogPage(calls: [], hasMore: false),
      notMigrated: true,
    );
    await t.pumpWidget(_wrap(api));
    await t.pump();
    await t.pump(const Duration(milliseconds: 50));
    expect(find.text('Call recording isn’t set up yet'), findsOneWidget);
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('tapping play fetches a fresh URL and starts the (fake) player', (
    t,
  ) async {
    _size(t, 900, 1600);
    final fake = _FakeAudio();
    final api = _FakeCallLogApi(
      page: CallLogPage(
        calls: [_call(id: 'a', recStatus: 'active')],
        hasMore: false,
      ),
    );
    await t.pumpWidget(_wrap(api, audio: () => fake));
    await t.pump();
    await t.pump(const Duration(milliseconds: 50));

    await t.tap(find.byIcon(Icons.play_circle_fill));
    await t.pump(); // _onPlayTapped sets loading
    await t.pump(
      const Duration(milliseconds: 50),
    ); // fetchRecordingUrl + setUrl + play resolve
    await t.pump(const Duration(milliseconds: 50)); // stateStream → playing

    expect(api.recordingUrlCalls, 1, reason: 'URL fetched lazily on the tap');
    expect(fake.setUrlCalled, isTrue);
    expect(fake.lastUrl, 'https://example.test/rec-a.mp3');
    expect(
      find.byIcon(Icons.pause_circle_filled),
      findsOneWidget,
      reason: 'now playing → pause control',
    );
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('mark-important toggle calls the API and fills the star', (
    t,
  ) async {
    _size(t, 900, 1600);
    final api = _FakeCallLogApi(
      page: CallLogPage(
        calls: [_call(id: 'a', recStatus: 'active')],
        hasMore: false,
      ),
    );
    await t.pumpWidget(_wrap(api));
    await t.pump();
    await t.pump(const Duration(milliseconds: 50));

    expect(find.byIcon(Icons.star_border_rounded), findsOneWidget);
    await t.tap(find.byIcon(Icons.star_border_rounded));
    await t.pump();
    await t.pump(const Duration(milliseconds: 50));

    expect(api.setImportantCalls, 1);
    expect(api.lastImportant, isTrue);
    expect(
      find.byIcon(Icons.star_rounded),
      findsOneWidget,
      reason: 'star fills after the 200',
    );
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('note dialog: Save disabled until non-empty, then saves', (
    t,
  ) async {
    _size(t, 900, 1600);
    final api = _FakeCallLogApi(
      page: CallLogPage(
        calls: [_call(id: 'a', recStatus: 'active')],
        hasMore: false,
      ),
    );
    await t.pumpWidget(_wrap(api));
    await t.pump();
    await t.pump(const Duration(milliseconds: 50));

    await t.tap(find.byIcon(Icons.more_vert));
    await t.pump();
    await t.pump(const Duration(milliseconds: 350)); // popup-menu route opens
    await t.tap(find.text('Add note'));
    await t.pump();
    await t.pump(const Duration(milliseconds: 350)); // dialog route opens

    expect(find.text('Add a note'), findsOneWidget);
    expect(find.text('Save'), findsOneWidget);

    await t.enterText(find.byType(EditableText).first, 'Call back at 6pm');
    await t.pump();
    await t.tap(find.text('Save'));
    await t.pump();
    await t.pump(
      const Duration(milliseconds: 400),
    ); // dialog close animation completes

    expect(api.addNoteCalls, 1, reason: 'note saved through the API');
    expect(
      find.text('Add a note'),
      findsNothing,
      reason: 'dialog closed after save',
    );
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('quick-note actions remain visible above a 320px keyboard', (
    t,
  ) async {
    _size(t, 320, 640);
    addTearDown(() => t.view.resetViewInsets());
    final api = _FakeCallLogApi(
      page: CallLogPage(
        calls: [_call(id: 'a', recStatus: 'active')],
        hasMore: false,
      ),
    );
    await t.pumpWidget(_wrap(api));
    await t.pump();
    await t.pump(const Duration(milliseconds: 50));
    expect(t.takeException(), isNull, reason: 'initial compact call card');

    await t.tap(find.byIcon(Icons.more_vert));
    await t.pump();
    await t.pump(const Duration(milliseconds: 350));
    expect(t.takeException(), isNull, reason: 'quick-actions menu');
    await t.tap(find.text('Add note'));
    await t.pump();
    await t.pump(const Duration(milliseconds: 350));
    expect(t.takeException(), isNull, reason: 'quick-note dialog');

    await t.tap(find.byType(EditableText).last);
    t.view.viewInsets = const FakeViewPadding(bottom: 260);
    t.binding.handleMetricsChanged();
    await t.pump();
    await t.pump(const Duration(milliseconds: 220));
    expect(t.takeException(), isNull, reason: 'keyboard-open dialog');

    const visibleBottom = 640.0 - 260.0;
    expect(
      t.getRect(find.text('Save')).bottom,
      lessThanOrEqualTo(visibleBottom),
    );
    expect(
      t.getRect(find.text('Cancel')).bottom,
      lessThanOrEqualTo(visibleBottom),
    );
    expect(find.byType(SingleChildScrollView), findsWidgets);
    await t.pumpWidget(const SizedBox());
  });

  // ── BUG-3: differentiated playback errors (no blanket "session expired" + dead Reload) ──
  testWidgets('play error: storage_not_configured → config copy, NO Reload', (
    t,
  ) async {
    _size(t, 900, 1600);
    final api =
        _FakeCallLogApi(
            page: CallLogPage(
              calls: [_call(id: 'a', recStatus: 'active')],
              hasMore: false,
            ),
          )
          ..urlError = DioException(
            requestOptions: RequestOptions(path: '/url'),
            response: Response(
              requestOptions: RequestOptions(path: '/url'),
              statusCode: 503,
              data: {'error': 'storage_not_configured'},
            ),
          );
    await t.pumpWidget(_wrap(api, audio: () => _FakeAudio()));
    await t.pump();
    await t.pump(const Duration(milliseconds: 50));

    await t.tap(find.byIcon(Icons.play_circle_fill));
    await t.pump();
    await t.pump(const Duration(milliseconds: 50));

    expect(
      find.text('Recording playback isn’t enabled for your workspace yet.'),
      findsOneWidget,
    );
    expect(
      find.text('Playback session expired.'),
      findsNothing,
      reason: 'no misleading TTL copy',
    );
    expect(
      find.text('Reload'),
      findsNothing,
      reason: 'a config gap can’t be fixed by a reload',
    );
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('play error: 404 → "no longer available", NO Reload', (t) async {
    _size(t, 900, 1600);
    final api =
        _FakeCallLogApi(
            page: CallLogPage(
              calls: [_call(id: 'a', recStatus: 'active')],
              hasMore: false,
            ),
          )
          ..urlError = DioException(
            requestOptions: RequestOptions(path: '/url'),
            response: Response(
              requestOptions: RequestOptions(path: '/url'),
              statusCode: 404,
              data: {'error': 'recording_not_found'},
            ),
          );
    await t.pumpWidget(_wrap(api, audio: () => _FakeAudio()));
    await t.pump();
    await t.pump(const Duration(milliseconds: 50));

    await t.tap(find.byIcon(Icons.play_circle_fill));
    await t.pump();
    await t.pump(const Duration(milliseconds: 50));

    expect(find.text('This recording is no longer available.'), findsOneWidget);
    expect(find.text('Reload'), findsNothing);
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('play error: a genuine expiry keeps "session expired" + Reload', (
    t,
  ) async {
    _size(t, 900, 1600);
    final api =
        _FakeCallLogApi(
            page: CallLogPage(
              calls: [_call(id: 'a', recStatus: 'active')],
              hasMore: false,
            ),
          )
          ..urlError = DioException(
            requestOptions: RequestOptions(path: '/url'),
            response: Response(
              requestOptions: RequestOptions(path: '/url'),
              statusCode: 410,
              data: {'error': 'gone'},
            ),
          );
    await t.pumpWidget(_wrap(api, audio: () => _FakeAudio()));
    await t.pump();
    await t.pump(const Duration(milliseconds: 50));

    await t.tap(find.byIcon(Icons.play_circle_fill));
    await t.pump();
    await t.pump(const Duration(milliseconds: 50));

    expect(find.text('Playback session expired.'), findsOneWidget);
    expect(
      find.text('Reload'),
      findsOneWidget,
      reason: 'a transient expiry IS worth a retry',
    );
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox());
  });

  // ── BUG-2: a stale URL result for a call the user switched away from must not stuck-spinner ──
  testWidgets(
    'rapid switch: stale URL result is ignored, new call plays, old returns to play',
    (t) async {
      _size(t, 900, 1600);
      final api = _RaceCallLogApi(
        page: CallLogPage(
          calls: [
            _call(id: 'a', recStatus: 'active'),
            _call(id: 'b', recStatus: 'active'),
          ],
          hasMore: false,
        ),
      );
      final player = _FakeAudio();
      await t.pumpWidget(_wrap(api, audio: () => player));
      await t.pump();
      await t.pump(const Duration(milliseconds: 50));

      expect(
        find.byIcon(Icons.play_circle_fill),
        findsNWidgets(2),
        reason: 'two playable calls',
      );

      // Tap A → its URL is left in-flight (gate not completed). A now shows a spinner.
      await t.tap(find.byIcon(Icons.play_circle_fill).at(0));
      await t.pump();
      await t.pump(const Duration(milliseconds: 50));
      // The remaining play icon is B; tap it → its URL also in-flight.
      await t.tap(find.byIcon(Icons.play_circle_fill).first);
      await t.pump();
      await t.pump(const Duration(milliseconds: 50));

      // Resolve B first (the active call): it should start playing.
      api.gates['b']!.complete('https://example.test/b.mp3');
      await t.pump();
      await t.pump(const Duration(milliseconds: 50));
      await t.pump(const Duration(milliseconds: 50));
      expect(
        find.byIcon(Icons.pause_circle_filled),
        findsOneWidget,
        reason: 'B is the active call → playing',
      );
      expect(player.lastUrl, 'https://example.test/b.mp3');

      // Now resolve A LATE — it's stale (no longer active) and must be ignored entirely.
      api.gates['a']!.complete('https://example.test/a.mp3');
      await t.pump();
      await t.pump(const Duration(milliseconds: 50));

      expect(
        player.lastUrl,
        'https://example.test/b.mp3',
        reason: 'stale A never set its URL on the player',
      );
      expect(
        find.byIcon(Icons.pause_circle_filled),
        findsOneWidget,
        reason: 'B still the only one playing',
      );
      expect(
        find.byIcon(Icons.play_circle_fill),
        findsOneWidget,
        reason: 'A returned to a normal play button, not a stuck spinner',
      );
      expect(
        find.text('Playback session expired.'),
        findsNothing,
        reason: 'no stale error stamped on A',
      );
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
    },
  );

  testWidgets('failed auto-pagination latches until explicit Retry', (t) async {
    _size(t, 900, 1600);
    final api = _FailingPagedCallLogApi(
      page1: CallLogPage(
        calls: [_call(id: 'a')],
        hasMore: true,
        nextCursor: (before: '2026-06-18T09:34:00Z', beforeId: 'a'),
      ),
    );
    await t.pumpWidget(_wrap(api));
    for (var i = 0; i < 6; i++) {
      await t.pump(const Duration(milliseconds: 60));
    }

    expect(
      api.fetchCount,
      2,
      reason: 'initial page + exactly one failed auto-page request',
    );
    expect(find.text('Retry older calls'), findsOneWidget);

    await t.tap(find.text('Retry older calls'));
    await t.pump();
    await t.pump(const Duration(milliseconds: 60));
    expect(
      api.fetchCount,
      3,
      reason: 'only an explicit retry starts another failed request',
    );
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('a play Future failure becomes an actionable player error', (
    t,
  ) async {
    _size(t, 900, 1600);
    final api = _FakeCallLogApi(
      page: CallLogPage(
        calls: [_call(id: 'a', recStatus: 'active')],
        hasMore: false,
      ),
    );
    await t.pumpWidget(_wrap(api, audio: () => _FailPlayAudio()));
    await t.pump();
    await t.pump(const Duration(milliseconds: 50));
    await t.tap(find.byIcon(Icons.play_circle_fill));
    await t.pump();
    await t.pump(const Duration(milliseconds: 50));

    expect(find.text('Could not play this recording.'), findsOneWidget);
    expect(find.text('Reload'), findsOneWidget);
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('320px cards show exact non-missed types and employee identity', (
    t,
  ) async {
    _size(t, 320, 1600);
    final api = _FakeCallLogApi(
      page: CallLogPage(
        calls: [
          _call(
            id: 'r',
            type: CallType.rejected,
            dur: 0,
            agentEmpCode: 'EMP-0421',
            agentName: 'Rina Sharma With A Long Name',
            agentBranchName: 'Gurugram Main Branch',
          ),
          _call(id: 'b', type: CallType.blocked, dur: 0),
          _call(id: 'v', type: CallType.voicemail, dur: 0),
          _call(id: 'u', type: CallType.unknown, dur: 0),
        ],
        hasMore: false,
      ),
    );
    await t.pumpWidget(_wrap(api));
    await t.pump();
    await t.pump(const Duration(milliseconds: 80));

    expect(find.text('Rejected call'), findsOneWidget);
    expect(find.text('Blocked call'), findsOneWidget);
    expect(find.text('Voicemail'), findsOneWidget);
    expect(find.text('Unknown call type'), findsOneWidget);
    expect(find.textContaining('EMP-0421 · Rina Sharma'), findsOneWidget);
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox());
  });
}
