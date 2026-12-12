import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/core/hrms_clay.dart';
import 'package:anvatrix_crm/models/call_log_entry.dart';
import 'package:anvatrix_crm/models/call_report_summary.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/pages/app/call_report_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/call_audio_player.dart';
import 'package:anvatrix_crm/services/call_log_api.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/services/realtime_service.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/loading_controller.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';
import 'package:anvatrix_crm/widgets/app_paged_data_table.dart';
import 'package:anvatrix_crm/widgets/app_searchable_select.dart';
import 'package:anvatrix_crm/widgets/filter_bar.dart';
import 'package:anvatrix_crm/widgets/paged_list_view.dart';

import 'support/hrms_visual_golden.dart';

// Day 101 — the Call report "All calls" tab: searchable Branch/Agent/Type filters, a Lead /
// Not-a-lead flag per call, and an in-card recording play control (URL fetched on tap via a FAKE
// audio handle — the real plugin throws off-device). Timed pump() (NOT pumpAndSettle): the player
// runs a live ticker.

class _DummyClient extends ApiClient {
  _DummyClient() : super(AppState());
}

CoachingQueueEntry _entry({
  required String id,
  CallType callType = CallType.outgoing,
  int durationSeconds = 65,
  DateTime? occurredAt,
  DateTime? startedAt,
  DateTime? endedAt,
  String? agentEmpCode = 'EMP-0042',
  String? agentBranchName = 'Mohali',
  String? customerId,
  String? customerName,
  String? phone,
  String recordingStatus = 'active',
}) => CoachingQueueEntry(
  id: id,
  callType: callType,
  // 04:01Z = 09:31 IST. Use an absolute instant so timezone-boundary tests
  // behave identically on developer machines and CI runners.
  occurredAt: occurredAt ?? DateTime.utc(2026, 6, 19, 4, 1),
  durationSeconds: durationSeconds,
  agentName: 'Lovpreet Singh',
  agentEmpCode: agentEmpCode,
  agentBranchName: agentBranchName,
  noteCount: 0,
  feedbackCount: 0,
  customerId: customerId,
  customerName: customerName,
  phone: phone,
  recordingStatus: recordingStatus,
  startedAt: startedAt,
  endedAt: endedAt,
);

// Owner rules (2026-07-22): no Other — total == incoming + outgoing + missed + blocked.
const _primaryAgentStats = CallStats(
  total: 110,
  incoming: 16,
  outgoing: 86,
  missed: 1,
  blocked: 7,
  connected: 37,
  talkSeconds: 1961,
  eligible: 37,
  recorded: 20,
);

const _secondaryAgentStats = CallStats(
  total: 3,
  incoming: 2,
  outgoing: 0,
  missed: 0,
  blocked: 1,
  connected: 2,
  talkSeconds: 56,
  eligible: 2,
  recorded: 1,
);

CallReportSummary _summary() => CallReportSummary(
  from: DateTime(2026, 5, 20),
  to: DateTime(2026, 6, 20),
  recordingsReady: true,
  totals: const CallStats(
    total: 113,
    incoming: 18,
    outgoing: 86,
    missed: 1,
    blocked: 8,
    connected: 39,
    talkSeconds: 2017,
    eligible: 39,
    recorded: 21,
  ),
  byBranch: const [
    BranchCallSummary(
      branchId: 'b1',
      branchName: 'HQ Bengaluru',
      stats: _primaryAgentStats,
    ),
    BranchCallSummary(
      branchId: 'b2',
      branchName: 'Pune Sales',
      stats: _secondaryAgentStats,
    ),
  ],
  byAgent: const [
    AgentCallSummary(
      agentId: 'a1',
      agentName: 'Lovpreet Singh',
      agentEmpCode: '301',
      branchId: 'b1',
      branchName: 'HQ Bengaluru',
      stats: _primaryAgentStats,
    ),
    AgentCallSummary(
      agentId: 'a2',
      agentName: 'Asha Rao',
      agentEmpCode: '001',
      branchId: 'b2',
      branchName: 'Pune Sales',
      stats: _secondaryAgentStats,
    ),
  ],
  byDay: [
    DayCallSummary(
      day: DateTime(2026, 6, 15),
      total: 15,
      incoming: 4,
      outgoing: 10,
      missed: 1,
      blocked: 0,
    ),
    DayCallSummary(
      day: DateTime(2026, 6, 16),
      total: 2,
      incoming: 0,
      outgoing: 0,
      missed: 0,
      blocked: 2,
    ),
    DayCallSummary(
      day: DateTime(2026, 6, 18),
      total: 44,
      incoming: 6,
      outgoing: 34,
      missed: 0,
      blocked: 4,
    ),
    DayCallSummary(
      day: DateTime(2026, 6, 19),
      total: 52,
      incoming: 8,
      outgoing: 42,
      missed: 0,
      blocked: 2,
    ),
  ],
  topCustomers: const [
    CustomerCallSummary(
      customerName: 'Vipin',
      phone: '+919358402382',
      total: 6,
      incoming: 3,
      outgoing: 2,
      missed: 1,
      blocked: 0,
      talkSeconds: 180,
    ),
  ],
);

CallReportSummary _summaryWithAgentCount(int count) {
  final oneCall = const CallStats(
    total: 1,
    incoming: 1,
    outgoing: 0,
    missed: 0,
    blocked: 0,
    connected: 1,
    talkSeconds: 30,
    eligible: 1,
    recorded: 1,
  );
  return CallReportSummary(
    from: DateTime(2026, 5, 20),
    to: DateTime(2026, 6, 20),
    recordingsReady: true,
    totals: CallStats(
      total: count,
      incoming: count,
      outgoing: 0,
      missed: 0,
      blocked: 0,
      connected: count,
      talkSeconds: count * 30,
      eligible: count,
      recorded: count,
    ),
    byBranch: [
      BranchCallSummary(
        branchId: 'b1',
        branchName: 'HQ Bengaluru',
        stats: CallStats(
          total: count,
          incoming: count,
          outgoing: 0,
          missed: 0,
          blocked: 0,
          connected: count,
          talkSeconds: count * 30,
          eligible: count,
          recorded: count,
        ),
      ),
    ],
    byAgent: List.generate(
      count,
      (index) => AgentCallSummary(
        agentId: 'agent-$index',
        agentName: 'Employee ${(index + 1).toString().padLeft(2, '0')}',
        agentEmpCode: 'EMP-${(index + 1).toString().padLeft(4, '0')}',
        branchId: 'b1',
        branchName: 'HQ Bengaluru',
        stats: oneCall,
      ),
    ),
    byDay: const [],
    topCustomers: const [],
  );
}

class _FakeReportApi extends CallLogApi {
  _FakeReportApi({
    required this.entries,
    CallReportSummary? summary,
    int? exactTotal,
  }) : exactTotal = exactTotal ?? entries.length,
       summary = summary ?? _summary(),
       super(_DummyClient());
  final List<CoachingQueueEntry> entries;
  final CallReportSummary summary;
  final int exactTotal;
  int recordingUrlCalls = 0;
  int summaryCalls = 0;
  int? lastReportPage;
  int? lastReportLimit;
  String? lastAgentId;
  String? lastSummaryBranchId;
  String? lastReportBranchId;
  String? lastReportFrom;
  String? lastReportTo;
  String? lastReportQuery;
  String? lastReportCallType;
  String? lastReportDurationBucket;
  String? lastReportLeadState;
  String? lastReportRecordingState;
  int exportCalls = 0;
  String? lastExportAgentId;
  String? lastExportBranchId;
  String? lastExportFrom;
  String? lastExportTo;
  String? lastExportQuery;
  String? lastExportCallType;
  String? lastExportDurationBucket;
  String? lastExportLeadState;
  String? lastExportRecordingState;
  final List<String?> summaryBranchIds = [];

  @override
  Future<CallReportSummary> fetchSummary({
    String? from,
    String? to,
    String? agentId,
    String? branchId,
  }) async {
    summaryCalls += 1;
    lastSummaryBranchId = branchId;
    summaryBranchIds.add(branchId);
    return summary;
  }

  @override
  Future<CoachingQueuePage> fetchReport({
    String? agentId,
    String? branchId,
    String? from,
    String? to,
    String? q,
    String? callType,
    String? durationBucket,
    String? leadState,
    String? recordingState,
    String? before,
    String? beforeId,
    int? limit,
  }) async {
    lastAgentId = agentId;
    lastReportBranchId = branchId;
    lastReportFrom = from;
    lastReportTo = to;
    lastReportQuery = q;
    lastReportCallType = callType;
    lastReportDurationBucket = durationBucket;
    lastReportLeadState = leadState;
    lastReportRecordingState = recordingState;
    return CoachingQueuePage(entries: entries, hasMore: false);
  }

  @override
  Future<PagedResult<CoachingQueueEntry>> fetchReportPage({
    required int page,
    required int limit,
    String? agentId,
    String? branchId,
    String? from,
    String? to,
    String? q,
    String? callType,
    String? durationBucket,
    String? leadState,
    String? recordingState,
  }) async {
    lastReportPage = page;
    lastReportLimit = limit;
    lastAgentId = agentId;
    lastReportBranchId = branchId;
    lastReportFrom = from;
    lastReportTo = to;
    lastReportQuery = q;
    lastReportCallType = callType;
    lastReportDurationBucket = durationBucket;
    lastReportLeadState = leadState;
    lastReportRecordingState = recordingState;
    return PagedResult<CoachingQueueEntry>(entries, exactTotal);
  }

  @override
  Future<Uint8List> exportReportCsv({
    String? agentId,
    String? branchId,
    String? from,
    String? to,
    String? q,
    String? callType,
    String? durationBucket,
    String? leadState,
    String? recordingState,
  }) async {
    exportCalls += 1;
    lastExportAgentId = agentId;
    lastExportBranchId = branchId;
    lastExportFrom = from;
    lastExportTo = to;
    lastExportQuery = q;
    lastExportCallType = callType;
    lastExportDurationBucket = durationBucket;
    lastExportLeadState = leadState;
    lastExportRecordingState = recordingState;
    return Uint8List.fromList(utf8.encode('"Emp code"\r\n'));
  }

  @override
  Future<String> fetchRecordingUrl(
    String callId, {
    bool download = false,
  }) async {
    recordingUrlCalls += 1;
    return 'https://example.test/rec-$callId.mp3';
  }
}

class _FakeAudio implements CallAudioHandle {
  final _state = StreamController<CallPlayerState>.broadcast();
  final _pos = StreamController<Duration>.broadcast();
  final _dur = StreamController<Duration?>.broadcast();

  @override
  Stream<CallPlayerState> get stateStream => _state.stream;
  @override
  Stream<Duration> get positionStream => _pos.stream;
  @override
  Stream<Duration?> get durationStream => _dur.stream;

  @override
  Future<void> setUrl(String url) async =>
      _dur.add(const Duration(seconds: 120));
  @override
  Future<void> setFilePath(String path) async =>
      _dur.add(const Duration(seconds: 120));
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

class _FailingPagedReportApi extends _FakeReportApi {
  _FailingPagedReportApi()
    : super(
        entries: [_entry(id: 'first', recordingStatus: 'none')],
      );

  int reportCalls = 0;

  @override
  Future<CoachingQueuePage> fetchReport({
    String? agentId,
    String? branchId,
    String? from,
    String? to,
    String? q,
    String? callType,
    String? durationBucket,
    String? leadState,
    String? recordingState,
    String? before,
    String? beforeId,
    int? limit,
  }) async {
    reportCalls++;
    if (before != null) throw StateError('offline');
    return CoachingQueuePage(
      entries: entries,
      hasMore: true,
      nextCursor: (before: '2026-06-19T09:31:00Z', beforeId: 'first'),
    );
  }
}

AppState _adminState() {
  final s = AppState();
  s.setSession(
    user: const AppUser(
      id: 'u1',
      tenantId: 't1',
      role: 'admin',
      name: 'Tester',
    ),
    accessToken: 'tok',
    refreshToken: 'ref',
  );
  return s;
}

Widget _host(
  CallLogApi api, {
  CallAudioHandle Function()? audioFactory,
  CallReportCsvSaver? csvSaver,
  ThemeMode themeMode = ThemeMode.light,
}) {
  final state = _adminState();
  final notifApi = NotificationApi(_DummyClient());
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<AppState>.value(value: state),
      ChangeNotifierProvider<LoadingController>(
        create: (_) => LoadingController(),
      ),
      Provider<CallLogApi>.value(value: api),
      Provider<NotificationApi>.value(value: notifApi),
      ChangeNotifierProvider<NotificationsController>(
        create: (_) => NotificationsController(notifApi, state),
      ),
      ChangeNotifierProvider<ThemeController>(
        create: (_) => ThemeController.initial(),
      ),
    ],
    child: MaterialApp(
      theme: buildLightTheme(),
      darkTheme: buildDarkTheme(),
      themeMode: themeMode,
      home: HrmsClayScope(
        child: CallReportPage(
          api: api,
          audioFactory: audioFactory,
          csvSaver: csvSaver,
        ),
      ),
    ),
  );
}

void _wide(WidgetTester tester) {
  tester.view.physicalSize = const Size(1400, 2200);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
}

Future<void> _openAllCalls(WidgetTester tester) async {
  for (var i = 0; i < 4; i++) {
    await tester.pump(const Duration(milliseconds: 80));
  }
  final allCallsTab = find.widgetWithText(Tab, 'All calls');
  await tester.ensureVisible(allCallsTab);
  await tester.tap(allCallsTab);
  // Cover the tab-switch animation + the tab's async summary/report loads (several frames).
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 80));
  }
}

Finder _selectWithLabel(String label) => find.byWidgetPredicate(
  (widget) => widget is AppSearchableSelect<String?> && widget.label == label,
);

String _dateOnly(DateTime date) =>
    '${date.year.toString().padLeft(4, '0')}-'
    '${date.month.toString().padLeft(2, '0')}-'
    '${date.day.toString().padLeft(2, '0')}';

List<String> _parseCsvRow(String line) {
  final cells = <String>[];
  final cell = StringBuffer();
  var quoted = false;
  for (var i = 0; i < line.length; i++) {
    final char = line[i];
    if (char == '"') {
      if (quoted && i + 1 < line.length && line[i + 1] == '"') {
        cell.write('"');
        i++;
      } else {
        quoted = !quoted;
      }
    } else if (char == ',' && !quoted) {
      cells.add(cell.toString());
      cell.clear();
    } else {
      cell.write(char);
    }
  }
  cells.add(cell.toString());
  return cells;
}

void main() {
  test('default report month follows IST across the UTC month boundary', () {
    final beforeIstMidnight = callReportDefaultIstRange(
      DateTime.utc(2026, 7, 31, 18, 29),
    );
    expect(beforeIstMidnight.start, DateTime(2026, 7, 1));
    expect(beforeIstMidnight.end, DateTime(2026, 7, 31));

    final afterIstMidnight = callReportDefaultIstRange(
      DateTime.utc(2026, 7, 31, 18, 30),
    );
    expect(afterIstMidnight.start, DateTime(2026, 8, 1));
    expect(afterIstMidnight.end, DateTime(2026, 8, 1));
  });

  test('Excel CSV bytes start with a UTF-8 BOM for Indic names', () {
    final bytes = utf8CsvWithBom('Name\nराज');
    expect(bytes[0], 0xEF);
    expect(bytes[1], 0xBB);
    expect(bytes[2], 0xBF);
    expect(utf8.decode(bytes.sublist(3)), 'Name\nराज');
  });

  test('call report renders fixed IST moments and honest calculated ends', () {
    final start = DateTime.utc(2026, 6, 19, 18, 29, 30);
    expect(callReportIstMoment(start), DateTime(2026, 6, 19, 23, 59, 30));

    final calculatedEnd = callReportCalculatedEndAt(start, 90);
    expect(calculatedEnd, DateTime.utc(2026, 6, 19, 18, 31));
    expect(callReportIstMoment(calculatedEnd!), DateTime(2026, 6, 20, 0, 1));
    expect(callReportCalculatedEndAt(start, 0), isNull);
    expect(callReportCalculatedEndAt(start, -1), isNull);
    final hangup = DateTime.utc(2026, 6, 19, 18, 32);
    expect(callReportCalculatedEndAt(start, 90, endedAt: hangup), hangup);
  });

  testWidgets('summary branch navigation uses the shared searchable select', (
    tester,
  ) async {
    _wide(tester);
    final api = _FakeReportApi(entries: [_entry(id: 'branch-navigation')]);
    await tester.pumpWidget(_host(api));
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 80));
    }

    expect(find.byType(PopupMenuButton<String>), findsNothing);
    expect(_selectWithLabel('Branch'), findsOneWidget);
    await tester.tap(_selectWithLabel('Branch'));
    await tester.pump();
    expect(find.text('Pune Sales'), findsWidgets);
    expect(find.text('Search branches'), findsOneWidget);

    await tester.tap(
      find.byKey(const ValueKey('call-report-branch-option-b2')),
    );
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 80));
    }
    expect(api.lastSummaryBranchId, 'b2');
    expect(tester.takeException(), isNull);
  });

  test('CSV TOTAL values stay aligned with all 14 employee-wise columns', () {
    const stats = CallStats(
      total: 12,
      incoming: 4,
      outgoing: 5,
      missed: 3,
      blocked: 0,
      connected: 9,
      talkSeconds: 540,
      eligible: 8,
      recorded: 7,
    );
    final summary = CallReportSummary(
      from: DateTime(2026, 7, 1),
      to: DateTime(2026, 7, 11),
      recordingsReady: true,
      totals: stats,
      byBranch: const [],
      byAgent: const [
        AgentCallSummary(
          agentId: 'a1',
          agentName: 'Asha Rao',
          agentEmpCode: 'EMP-007',
          branchName: 'Pune',
          stats: stats,
        ),
      ],
      byDay: const [],
      topCustomers: const [],
    );

    final rows = buildCallReportCsv(
      summary,
    ).trimRight().split(RegExp(r'\r?\n'));
    final header = _parseCsvRow(
      rows.firstWhere((row) => row.startsWith('"Emp code"')),
    );
    final agent = _parseCsvRow(
      rows.firstWhere((row) => row.startsWith('"EMP-007"')),
    );
    final total = _parseCsvRow(
      rows.firstWhere((row) => row.startsWith('"TOTAL"')),
    );

    expect(header, hasLength(14));
    expect(agent, hasLength(header.length));
    expect(total, hasLength(header.length));
    expect(total[header.indexOf('Employee')], isEmpty);
    expect(total[header.indexOf('Branch')], isEmpty);
    expect(total[header.indexOf('Total')], '12');
    expect(total[header.indexOf('Incoming')], '4');
    expect(total[header.indexOf('Outgoing')], '5');
    expect(total[header.indexOf('Missed')], '3');
    expect(total[header.indexOf('Blocked')], '0');
    expect(total[header.indexOf('Connected')], '9');
    expect(total[header.indexOf('Connected %')], '75');
    // Owner rule (2026-07-22): talk-time figures export as hh:mm:ss.
    expect(total[header.indexOf('Talk time (hh:mm:ss)')], '00:09:00');
    expect(total[header.indexOf('Avg call (hh:mm:ss)')], '00:01:00');
    expect(total[header.indexOf('Recorded')], '7');
    expect(total[header.indexOf('Eligible')], '8');
  });

  testWidgets('Report export is honestly labelled and contains summary only', (
    tester,
  ) async {
    _wide(tester);
    final saved = <({String name, String csv})>[];
    final api = _FakeReportApi(entries: const []);
    await tester.pumpWidget(
      _host(
        api,
        csvSaver: ({required name, required bytes}) async {
          saved.add((name: name, csv: utf8.decode(bytes)));
        },
      ),
    );
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 80));
    }

    expect(find.text('Export summary CSV'), findsOneWidget);
    await tester.tap(find.text('Export summary CSV'));
    await tester.pump();

    expect(saved, hasLength(1));
    expect(saved.single.name, startsWith('call-report-summary-'));
    expect(saved.single.csv, contains('Call report summary'));
    expect(saved.single.csv, contains('Calls per day'));
    expect(saved.single.csv, contains('Branch-wise'));
    expect(saved.single.csv, isNot(contains('Emp code')));
    expect(saved.single.csv, isNot(contains('Lovpreet Singh')));
    expect(api.exportCalls, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'Employee-wise export applies date, branch, code, employee and search to the full set',
    (tester) async {
      _wide(tester);
      final saved = <({String name, String csv})>[];
      final api = _FakeReportApi(entries: const []);
      await tester.pumpWidget(
        _host(
          api,
          csvSaver: ({required name, required bytes}) async {
            saved.add((name: name, csv: utf8.decode(bytes)));
          },
        ),
      );
      for (var i = 0; i < 5; i++) {
        await tester.pump(const Duration(milliseconds: 80));
      }
      await tester.tap(find.widgetWithText(Tab, 'Employee-wise'));
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 80));
      }

      var table = tester.widget<AppPagedDataTable<AgentCallSummary>>(
        find.byType(AppPagedDataTable<AgentCallSummary>),
      );
      table.columnFilters[2]!.onChanged('b2');
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 80));
      }
      table = tester.widget<AppPagedDataTable<AgentCallSummary>>(
        find.byType(AppPagedDataTable<AgentCallSummary>),
      );
      table.columnFilters[0]!.onChanged('001');
      table.columnFilters[1]!.onChanged('a2');
      await tester.pump();
      final employeeSearch = find.byWidgetPredicate(
        (widget) =>
            widget is TextField &&
            widget.decoration?.hintText == 'Search by employee, code or branch',
      );
      expect(employeeSearch, findsOneWidget);
      await tester.enterText(employeeSearch, 'Asha');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 1));

      expect(find.text('Export employee CSV'), findsOneWidget);
      await tester.tap(find.text('Export employee CSV'));
      await tester.pump();

      expect(api.summaryBranchIds, contains('b2'));
      expect(saved, hasLength(1));
      expect(saved.single.name, startsWith('call-report-employee-wise-'));
      expect(saved.single.csv, contains('Asha Rao'));
      expect(saved.single.csv, contains('"001"'));
      expect(saved.single.csv, isNot(contains('Lovpreet Singh')));
      final totalRow = saved.single.csv
          .trimRight()
          .split(RegExp(r'\r?\n'))
          .firstWhere((row) => row.startsWith('"TOTAL"'));
      final total = _parseCsvRow(totalRow);
      expect(total[3], '3');
      expect(total[4], '2');
      expect(total[5], '0');
      expect(api.exportCalls, 0);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'All calls export forwards search and all seven visible filters',
    (tester) async {
      _wide(tester);
      final saved = <({String name, String csv})>[];
      final api = _FakeReportApi(entries: [_entry(id: 'export-call')]);
      await tester.pumpWidget(
        _host(
          api,
          csvSaver: ({required name, required bytes}) async {
            saved.add((name: name, csv: utf8.decode(bytes)));
          },
        ),
      );
      await _openAllCalls(tester);

      var table = tester.widget<AppPagedDataTable<CoachingQueueEntry>>(
        find.byType(AppPagedDataTable<CoachingQueueEntry>),
      );
      table.columnFilters[3]!.onChanged('b2');
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 80));
      }
      table = tester.widget<AppPagedDataTable<CoachingQueueEntry>>(
        find.byType(AppPagedDataTable<CoachingQueueEntry>),
      );
      table.columnFilters[2]!.onChanged('a2');
      table.columnFilters[6]!.onChanged('outgoing');
      table.columnFilters[10]!.onChanged('five_plus_min');
      table.columnFilters[11]!.onChanged('linked');
      table.columnFilters[12]!.onChanged('ready');
      await tester.pump();
      final callSearch = find.byWidgetPredicate(
        (widget) =>
            widget is TextField &&
            widget.decoration?.hintText == 'Search calls by number or name',
      );
      expect(callSearch, findsOneWidget);
      await tester.enterText(callSearch, '  Vipin  ');
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump(const Duration(milliseconds: 1));

      expect(find.text('Export calls CSV'), findsOneWidget);
      await tester.tap(find.text('Export calls CSV'));
      await tester.pump();

      final expectedRange = callReportDefaultIstRange(DateTime.now());
      expect(api.exportCalls, 1);
      expect(api.lastExportAgentId, 'a2');
      expect(api.lastExportBranchId, 'b2');
      expect(api.lastExportFrom, _dateOnly(expectedRange.start));
      expect(api.lastExportTo, _dateOnly(expectedRange.end));
      expect(api.lastExportQuery, 'Vipin');
      expect(api.lastExportCallType, 'outgoing');
      expect(api.lastExportDurationBucket, 'five_plus_min');
      expect(api.lastExportLeadState, 'linked');
      expect(api.lastExportRecordingState, 'ready');
      expect(saved, hasLength(1));
      expect(saved.single.name, startsWith('call-report-all-calls-'));
      expect(saved.single.csv, contains('Emp code'));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'All calls labels exact non-direction types and hides recording actions',
    (tester) async {
      _wide(tester);
      await tester.pumpWidget(
        _host(
          _FakeReportApi(
            entries: [
              _entry(
                id: 'rejected',
                callType: CallType.rejected,
                recordingStatus: 'active',
              ),
              _entry(
                id: 'blocked',
                callType: CallType.blocked,
                recordingStatus: 'active',
              ),
              _entry(
                id: 'voicemail',
                callType: CallType.voicemail,
                recordingStatus: 'active',
              ),
              _entry(
                id: 'unknown',
                callType: CallType.unknown,
                recordingStatus: 'active',
              ),
            ],
          ),
        ),
      );
      await _openAllCalls(tester);

      for (final label in const [
        'Rejected',
        'Blocked',
        'Voicemail',
        'Unknown',
      ]) {
        expect(find.text(label), findsOneWidget);
      }
      expect(find.byTooltip('Download recording'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  for (final dark in [false, true]) {
    testWidgets(
      'All calls uses cards through 1023 and an exact table from 1024 (${dark ? 'dark' : 'light'})',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        for (final width in const [1023.0, 1024.0]) {
          tester.view.physicalSize = Size(width, 1100);
          await tester.pumpWidget(
            _host(
              _FakeReportApi(
                entries: [
                  _entry(
                    id: 'call-$width',
                    customerId: 'lead-1',
                    customerName: 'Acme Buyer',
                    phone: '+919999999999',
                  ),
                ],
              ),
              themeMode: dark ? ThemeMode.dark : ThemeMode.light,
            ),
          );
          await _openAllCalls(tester);

          if (width < 1024) {
            expect(find.byType(DataTable), findsNothing);
            expect(find.text('1 loaded'), findsNothing);
            expect(find.byType(FilterFab), findsOneWidget);
            expect(find.byType(FloatingActionButton), findsOneWidget);
          } else {
            expect(find.byType(DataTable), findsOneWidget);
            expect(
              find.byType(AppPagedDataTable<CoachingQueueEntry>),
              findsOneWidget,
            );
            final registry = tester
                .widget<AppPagedDataTable<CoachingQueueEntry>>(
                  find.byType(AppPagedDataTable<CoachingQueueEntry>),
                );
            expect(
              registry.columns
                  .map((column) => (column.label as Text).data)
                  .toList(),
              const [
                'EMP CODE',
                'ACTION',
                'AGENT',
                'BRANCH',
                'CONTACT',
                'PHONE',
                'TYPE',
                'DATE',
                'CALL START TIME',
                'CALL END TIME',
                'DURATION',
                'LEAD',
                'RECORDING',
              ],
            );
            expect(find.text('1 loaded'), findsNothing);
            expect(find.text('Total pages: 1 | Records: 1'), findsOneWidget);
            expect(find.byType(FilterFab), findsNothing);
            expect(find.text('EMP CODE'), findsOneWidget);
            expect(find.text('CONTACT'), findsOneWidget);
            expect(find.text('PHONE'), findsOneWidget);
          }
          expect(tester.takeException(), isNull);
        }
      },
    );
  }

  testWidgets('desktop All calls keeps an exact zero-record footer', (
    tester,
  ) async {
    _wide(tester);
    await tester.pumpWidget(_host(_FakeReportApi(entries: const [])));
    await _openAllCalls(tester);

    expect(find.byType(AppPagedDataTable<CoachingQueueEntry>), findsOneWidget);
    expect(find.text('No calls in this period'), findsOneWidget);
    expect(find.text('Total pages: 1 | Records: 0'), findsOneWidget);
    expect(find.textContaining('loaded'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'Report keeps employee/customer detail out and plots every daily total',
    (tester) async {
      _wide(tester);
      await tester.pumpWidget(_host(_FakeReportApi(entries: const [])));
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 80));
      }

      expect(find.text('Call mix'), findsOneWidget);
      expect(find.text('Calls per day'), findsOneWidget);
      expect(find.text('113 total'), findsOneWidget);
      // No Other anywhere; Blocked appears as its own KPI card + donut legend
      // (+ a dot on each branch card).
      expect(find.text('Other'), findsNothing);
      expect(find.text('Blocked'), findsWidgets);
      expect(find.text('Agent-wise'), findsNothing);
      expect(find.text('Most active numbers'), findsNothing);
      expect(find.text('Vipin'), findsNothing);

      final chart = tester.widget<BarChart>(
        find.byKey(const ValueKey('call-report-calls-per-day-chart')),
      );
      final totals = chart.data.barGroups
          .expand((group) => group.barRods)
          .map((rod) => rod.toY)
          .toList();
      expect(totals, containsAll(<double>[2, 15, 44, 52]));
      expect(
        totals.where((value) => value > 0),
        hasLength(4),
        reason: 'zero-filled date gaps stay zero while every active day paints',
      );
      expect(tester.takeException(), isNull);
    },
  );

  for (final dark in [false, true]) {
    for (final width in [320.0, 360.0, 390.0, 768.0, 1023.0, 1024.0, 1440.0]) {
      testWidgets(
        'Employee-wise switches cards/table at ${width.toInt()}px ${dark ? 'dark' : 'light'}',
        (tester) async {
          tester.view.physicalSize = Size(width, 1800);
          tester.view.devicePixelRatio = 1;
          addTearDown(() {
            tester.view.resetPhysicalSize();
            tester.view.resetDevicePixelRatio();
          });
          await tester.pumpWidget(
            _host(
              _FakeReportApi(entries: const []),
              themeMode: dark ? ThemeMode.dark : ThemeMode.light,
            ),
          );
          for (var i = 0; i < 4; i++) {
            await tester.pump(const Duration(milliseconds: 80));
          }
          expect(
            tester.takeException(),
            isNull,
            reason: 'initial report layout',
          );
          expect(
            find.byTooltip('Select date range'),
            width <= 900 ? findsOneWidget : findsNothing,
          );
          expect(find.text('Call mix'), findsOneWidget);
          expect(find.text('Calls per day'), findsOneWidget);
          expect(find.text('Agent-wise'), findsNothing);
          expect(find.text('Most active numbers'), findsNothing);
          expect(find.text('Vipin'), findsNothing);

          final mixRect = tester.getRect(
            find.byKey(const ValueKey('call-report-call-mix-panel')),
          );
          final dayRect = tester.getRect(
            find.byKey(const ValueKey('call-report-calls-per-day-panel')),
          );
          expect(mixRect.height, closeTo(dayRect.height, 0.01));
          expect(mixRect.width, closeTo(dayRect.width, 0.01));
          if ((mixRect.left - dayRect.left).abs() > 1) {
            expect(mixRect.top, closeTo(dayRect.top, 0.01));
          } else {
            expect(mixRect.left, closeTo(dayRect.left, 0.01));
          }

          await tester.tap(find.widgetWithText(Tab, 'Employee-wise'));
          for (var i = 0; i < 6; i++) {
            await tester.pump(const Duration(milliseconds: 80));
          }
          if (width < 1024) {
            expect(find.byType(DataTable), findsNothing);
            expect(find.text('Agent-wise'), findsOneWidget);
            expect(find.text('Total calls'), findsNWidgets(2));
            expect(find.text('Connected %'), findsNWidgets(2));
            expect(find.byTooltip('Filters'), findsOneWidget);
            expect(find.byTooltip('Select date range'), findsNothing);
          } else {
            expect(find.byType(DataTable), findsOneWidget);
            expect(find.text('TOTAL CALLS'), findsOneWidget);
            expect(find.text('TOTAL TALK TIME'), findsOneWidget);
            expect(find.text('AVG TALK TIME'), findsOneWidget);
            expect(find.text('CONNECTED %'), findsOneWidget);
            expect(find.text('Total calls'), findsNothing);
            expect(find.text('Total pages: 1 | Records: 2'), findsOneWidget);
          }
          if (width >= 1024) {
            expect(find.byTooltip('Filters'), findsNothing);
            expect(find.byTooltip('Select date range'), findsNothing);
          }
          expect(tester.takeException(), isNull);
        },
      );
    }
  }

  testWidgets('compact Employee-wise keeps nine always-visible coloured KPIs', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    final api = _FakeReportApi(entries: const []);
    await tester.pumpWidget(_host(api));
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(milliseconds: 80));
    }
    await tester.tap(find.widgetWithText(Tab, 'Employee-wise'));
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 80));
    }

    for (final label in const [
      'Total calls',
      'Total incoming',
      'Total missed calls',
      'Total blocked calls',
      'Total outgoing',
      'Total talk time',
      'Avg talk time',
      'Total connected',
      'Connected %',
    ]) {
      expect(find.text(label), findsNWidgets(2));
    }
    // Owner rule (2026-07-22): talk-time figures render as hh:mm:ss.
    for (final value in const [
      '00:32:41',
      '00:00:53',
      '00:00:56',
      '00:00:28',
    ]) {
      expect(find.text(value), findsOneWidget);
    }
    expect(find.byType(DataTable), findsNothing);
    expect(find.text('301'), findsOneWidget);
    expect(find.text('001'), findsOneWidget);
    expect(find.text('HQ Bengaluru'), findsOneWidget);
    expect(find.text('Pune Sales'), findsOneWidget);
    expect(find.byType(FilterFab), findsOneWidget);
    await tester.tap(find.byType(FloatingActionButton));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    final compactFilters = tester
        .widgetList<AppSearchableSelect<String?>>(
          find.byType(AppSearchableSelect<String?>),
        )
        .map((select) => select.label)
        .toList();
    expect(compactFilters, ['Emp code', 'Employee', 'Branch', 'Date']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('desktop Employee-wise uses one atomic 50/page table', (
    tester,
  ) async {
    _wide(tester);
    final api = _FakeReportApi(entries: const []);
    await tester.pumpWidget(_host(api));
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(milliseconds: 80));
    }
    await tester.tap(find.widgetWithText(Tab, 'Employee-wise'));
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 80));
    }

    final registry = tester.widget<AppPagedDataTable<AgentCallSummary>>(
      find.byType(AppPagedDataTable<AgentCallSummary>),
    );
    final table = tester.widget<DataTable>(find.byType(DataTable));
    expect(
      registry.columns.map((column) => (column.label as Text).data).toList(),
      const [
        'EMP CODE',
        'EMPLOYEE',
        'BRANCH',
        'TOTAL CALLS',
        'INCOMING',
        'OUTGOING',
        'MISSED',
        'BLOCKED',
        'CONNECTED',
        'TOTAL TALK TIME',
        'AVG TALK TIME',
        'CONNECTED %',
      ],
    );
    expect(registry.columnFilters.keys, [0, 1, 2]);
    expect(registry.columnFilters[0]!.label, 'Emp code');
    expect(registry.columnFilters[1]!.label, 'Employee');
    expect(registry.columnFilters[2]!.label, 'Branch');
    expect(registry.columns.take(3).every((column) => !column.numeric), isTrue);
    expect(registry.columns.skip(3).every((column) => column.numeric), isTrue);
    // Data tables expose no user-facing sorting (16-Jul-2026 owner order).
    expect(registry.columns.every((column) => column.onSort == null), isTrue);
    expect(find.text('301'), findsOneWidget);
    expect(find.text('Lovpreet Singh'), findsOneWidget);
    // BLOCKED is the server's own bucket; incoming + outgoing + missed + blocked
    // reconciles to TOTAL CALLS (16+86+1+7=110; 2+0+0+1=3). Talk figures are hh:mm:ss.
    expect((table.rows[0].cells[7].child as Text).data, '7');
    expect((table.rows[1].cells[7].child as Text).data, '1');
    expect((table.rows[0].cells[9].child as Text).data, '00:32:41');
    expect((table.rows[1].cells[9].child as Text).data, '00:00:56');
    expect((table.rows[0].cells[10].child as Text).data, '00:00:53');
    expect((table.rows[1].cells[10].child as Text).data, '00:00:28');
    expect(find.text('34%'), findsOneWidget);
    expect(find.text('Total pages: 1 | Records: 2'), findsOneWidget);

    registry.columnFilters[1]!.onChanged('a2');
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 80));
    }
    expect(find.text('Asha Rao'), findsOneWidget);
    expect(find.text('Lovpreet Singh'), findsNothing);
    expect(find.text('Total pages: 1 | Records: 1'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'Employee-wise pages 51 rows and preserves page on realtime refresh',
    (tester) async {
      _wide(tester);
      final api = _FakeReportApi(
        entries: const [],
        summary: _summaryWithAgentCount(51),
      );
      await tester.pumpWidget(_host(api));
      for (var i = 0; i < 4; i++) {
        await tester.pump(const Duration(milliseconds: 80));
      }
      await tester.tap(find.widgetWithText(Tab, 'Employee-wise'));
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 80));
      }

      expect(find.text('Total pages: 2 | Records: 51'), findsOneWidget);
      expect(find.text('EMP-0001'), findsOneWidget);
      expect(find.text('EMP-0051'), findsNothing);
      final nextPage = find.byTooltip('Next page');
      expect(nextPage, findsOneWidget);
      await tester.ensureVisible(nextPage);
      await tester.pump(const Duration(milliseconds: 200));
      await tester.tap(nextPage);
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 80));
      }
      expect(find.text('Page 2'), findsOneWidget);
      expect(find.text('EMP-0051'), findsOneWidget);

      final beforeRefresh = api.summaryCalls;
      RealtimeService.instance.debugEmit('calls');
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 80));
      }
      expect(api.summaryCalls, greaterThan(beforeRefresh));
      expect(find.text('Page 2'), findsOneWidget);
      expect(find.text('EMP-0051'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('All calls tab shows lead flags + searchable filters', (
    tester,
  ) async {
    _wide(tester);
    final api = _FakeReportApi(
      entries: [
        _entry(
          id: 'c1',
          durationSeconds: 0,
          customerId: 'cust1',
          customerName: 'Rahul Verma',
          phone: '+916307061352',
        ),
        _entry(
          id: 'c2',
          durationSeconds: 3661,
          phone: '+919358402382',
          recordingStatus: 'none',
        ),
      ],
    );
    await tester.pumpWidget(_host(api));
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(milliseconds: 80));
    }
    expect(find.textContaining('Report period:'), findsOneWidget);
    await _openAllCalls(tester);

    // Lead flag: the customer-linked call shows "Lead", the unlinked one "Not a lead".
    expect(find.text('Lead'), findsOneWidget);
    expect(find.text('Not a lead'), findsOneWidget);
    expect(find.text('00:00:00'), findsOneWidget);
    expect(find.text('01:01:01'), findsOneWidget);
    expect(find.text('Total pages: 1 | Records: 2'), findsOneWidget);
    // All seven desktop filters live only in their matching atomic headers.
    final headerFilters = tester
        .widgetList<AppSearchableSelect<String?>>(
          find.byType(AppSearchableSelect<String?>),
        )
        .where((select) => select.tableHeaderTrigger)
        .toList();
    expect(headerFilters, hasLength(7));
    expect(
      headerFilters.map((select) => select.tableHeaderLabel),
      containsAll([
        'AGENT',
        'BRANCH',
        'TYPE',
        'DATE',
        'DURATION',
        'LEAD',
        'RECORDING',
      ]),
    );
    expect(
      headerFilters.map((select) => select.tableHeaderLabel),
      isNot(contains('OCCURRED')),
    );
    expect(find.text('All branches'), findsNothing);
    expect(find.textContaining('Report period:'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  for (final dark in [false, true]) {
    for (final width in [320.0, 360.0, 390.0, 768.0, 1024.0, 1440.0]) {
      testWidgets(
        'All calls duration is HH:mm:ss at ${width.toInt()}px ${dark ? 'dark' : 'light'}',
        (tester) async {
          tester.view.physicalSize = Size(width, 1200);
          tester.view.devicePixelRatio = 1;
          addTearDown(() {
            tester.view.resetPhysicalSize();
            tester.view.resetDevicePixelRatio();
          });
          await tester.pumpWidget(
            _host(
              _FakeReportApi(
                entries: [
                  _entry(
                    id: 'duration-${width.toInt()}-$dark',
                    durationSeconds: 43,
                    occurredAt: DateTime.utc(2026, 6, 19, 4, 1, 30),
                    recordingStatus: 'none',
                  ),
                ],
              ),
              themeMode: dark ? ThemeMode.dark : ThemeMode.light,
            ),
          );
          await _openAllCalls(tester);

          expect(find.textContaining('19-Jun-2026'), findsOneWidget);
          expect(find.textContaining('09:31 AM'), findsOneWidget);
          expect(find.textContaining('09:32 AM'), findsOneWidget);
          expect(find.textContaining('00:00:43'), findsOneWidget);
          if (width < 1024) {
            expect(find.text('EMP-0042'), findsOneWidget);
            expect(
              find.textContaining('Lovpreet Singh · Mohali'),
              findsOneWidget,
            );
            expect(
              find.byKey(
                ValueKey('call-report-card-duration-${width.toInt()}-$dark'),
              ),
              findsOneWidget,
            );
          }
          expect(tester.takeException(), isNull);
        },
      );
    }
  }

  testWidgets(
    'All calls Date stays on occurred_at when started_at is the previous IST day',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 1200);
      tester.view.devicePixelRatio = 1;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
      await tester.pumpWidget(
        _host(
          _FakeReportApi(
            entries: [
              _entry(
                id: 'hangup-clock-date',
                durationSeconds: 600,
                occurredAt: DateTime.utc(2026, 6, 19, 4, 1),
                startedAt: DateTime.utc(2026, 6, 18, 18, 0),
                endedAt: DateTime.utc(2026, 6, 19, 4, 1),
                recordingStatus: 'none',
              ),
            ],
          ),
        ),
      );
      await _openAllCalls(tester);

      expect(find.textContaining('19-Jun-2026'), findsWidgets);
      expect(find.textContaining('18-Jun-2026'), findsNothing);
      expect(find.textContaining('11:30 PM'), findsOneWidget);
      expect(find.textContaining('09:31 AM'), findsWidgets);
      expect(find.textContaining('00:10:00'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('compact All calls keeps one filter FAB and no date FAB', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    final api = _FakeReportApi(
      entries: [
        _entry(
          id: 'compact-duration',
          durationSeconds: 43,
          recordingStatus: 'none',
        ),
      ],
    );
    await tester.pumpWidget(_host(api));
    await _openAllCalls(tester);

    expect(find.byTooltip('Select date range'), findsNothing);
    expect(find.byTooltip('Filters'), findsOneWidget);
    expect(find.byType(FloatingActionButton), findsOneWidget);
    expect(find.textContaining('00:00:43'), findsOneWidget);

    await tester.tap(find.byType(FloatingActionButton));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    final compactFilters = tester
        .widgetList<AppSearchableSelect<String?>>(
          find.byType(AppSearchableSelect<String?>),
        )
        .toList();
    expect(compactFilters.map((select) => select.label), [
      'Agent',
      'Branch',
      'Type',
      'Date',
      'Duration',
      'Lead',
      'Recording',
    ]);

    await tester.tap(_selectWithLabel('Date'));
    await tester.pump();
    // Assert the presets as DATA, not as rendered-text counts. Two presets can
    // describe the same window on some days -- on the 30th of a 31-day month
    // `last_30_days` (today-29) and `this_month` both start on the 1st -- and
    // _reportDateFilterValue then resolves to the earlier one, so its label is
    // painted on the trigger as well as in the list. Counting occurrences made
    // this test fail on the 7th and the 30th of every month.
    final dateSelect = tester.widget<AppSearchableSelect<String?>>(
      _selectWithLabel('Date'),
    );
    expect(dateSelect.items.map((item) => item.label), [
      'Today',
      'Last 7 days',
      'Last 30 days',
      'This month',
      'Choose date range...',
    ]);

    await tester.tap(find.text('Last 7 days').last);
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 80));
    }
    final today = callReportIstDay(DateTime.now());
    expect(
      api.lastReportFrom,
      _dateOnly(today.subtract(const Duration(days: 6))),
    );
    expect(api.lastReportTo, _dateOnly(today));
    expect(tester.takeException(), isNull);
  });

  testWidgets('agent filter narrows the report query', (tester) async {
    _wide(tester);
    final api = _FakeReportApi(
      entries: [_entry(id: 'c1', phone: '+916307061352')],
    );
    await tester.pumpWidget(_host(api));
    await _openAllCalls(tester);

    await tester.tap(_selectWithLabel('Agent'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    await tester.tap(find.text('Asha Rao').last);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));

    expect(api.lastAgentId, 'a2');
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'duration, lead and recording headers forward one exact report scope',
    (tester) async {
      _wide(tester);
      final api = _FakeReportApi(
        entries: [
          _entry(
            id: 'filter-scope',
            durationSeconds: 3661,
            recordingStatus: 'none',
          ),
        ],
      );
      await tester.pumpWidget(_host(api));
      await _openAllCalls(tester);

      tester
          .widget<AppSearchableSelect<String?>>(_selectWithLabel('Duration'))
          .onChanged('five_plus_min');
      for (var i = 0; i < 5; i++) {
        await tester.pump(const Duration(milliseconds: 80));
      }

      tester
          .widget<AppSearchableSelect<String?>>(_selectWithLabel('Lead'))
          .onChanged('not_linked');
      for (var i = 0; i < 5; i++) {
        await tester.pump(const Duration(milliseconds: 80));
      }

      tester
          .widget<AppSearchableSelect<String?>>(_selectWithLabel('Recording'))
          .onChanged('none');
      for (var i = 0; i < 5; i++) {
        await tester.pump(const Duration(milliseconds: 80));
      }

      expect(api.lastReportDurationBucket, 'five_plus_min');
      expect(api.lastReportLeadState, 'not_linked');
      expect(api.lastReportRecordingState, 'none');
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'All calls branch filter updates the single page-level branch owner',
    (tester) async {
      _wide(tester);
      final api = _FakeReportApi(entries: [_entry(id: 'c1')]);
      await tester.pumpWidget(_host(api));
      await _openAllCalls(tester);

      await tester.tap(_selectWithLabel('Branch'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      await tester.tap(find.text('Pune Sales').last);
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 80));
      }

      expect(api.summaryBranchIds, contains('b2'));
      expect(api.lastReportBranchId, 'b2');
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('tapping play fetches a URL and starts the recording', (
    tester,
  ) async {
    _wide(tester);
    final audio = _FakeAudio();
    final api = _FakeReportApi(
      entries: [
        _entry(
          id: 'c1',
          customerId: 'cust1',
          customerName: 'Rahul Verma',
          phone: '+916307061352',
        ),
      ],
    );
    await tester.pumpWidget(_host(api, audioFactory: () => audio));
    await _openAllCalls(tester);

    await tester.tap(find.byIcon(Icons.play_arrow_rounded));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));

    expect(api.recordingUrlCalls, 1);
    // Now playing → pause icon + a seek slider appear in the inline player.
    expect(find.byIcon(Icons.pause_rounded), findsOneWidget);
    expect(find.byType(Slider), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'All calls play Future failures become an actionable retry state',
    (tester) async {
      _wide(tester);
      final api = _FakeReportApi(entries: [_entry(id: 'c1')]);
      await tester.pumpWidget(_host(api, audioFactory: () => _FailPlayAudio()));
      await _openAllCalls(tester);

      await tester.tap(find.byIcon(Icons.play_arrow_rounded));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));

      expect(find.text('Could not play this recording.'), findsOneWidget);
      expect(find.text('Retry'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('failed All calls auto-pagination waits for explicit retry', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 1100);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    final api = _FailingPagedReportApi();
    await tester.pumpWidget(_host(api));
    await _openAllCalls(tester);
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 80));
    }

    expect(
      api.reportCalls,
      2,
      reason: 'initial page + one failed automatic next page',
    );
    expect(find.text('Retry load more'), findsOneWidget);
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(milliseconds: 80));
    }
    expect(api.reportCalls, 2, reason: 'a failed footer must not request-loop');

    await tester.tap(find.text('Retry load more'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    expect(api.reportCalls, 3);
    expect(tester.takeException(), isNull);
  });

  // Issue 6 — the Report (analytics) tab must auto-update like the All-calls tab: a phone syncing a
  // call / a recording landing pings 'calls' over SSE, and the KPIs/charts re-roll on their own with
  // NO manual refresh. Regression guard for the AutoRefreshMixin wiring on _CallReportPageState.
  testWidgets('Report tab re-rolls on a realtime "calls" push (auto-sync)', (
    tester,
  ) async {
    _wide(tester);
    final api = _FakeReportApi(entries: const []);
    await tester.pumpWidget(_host(api));
    // Let the Report tab's initial summary load settle (lands on the Report tab by default).
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(milliseconds: 80));
    }
    final before = api.summaryCalls;
    expect(before, greaterThanOrEqualTo(1)); // the initial load happened

    // Simulate the server's "calls changed" push — the report must silently re-fetch.
    RealtimeService.instance.debugEmit('calls');
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(milliseconds: 80));
    }
    expect(
      api.summaryCalls,
      greaterThan(before),
    ); // re-rolled without a manual refresh
    expect(tester.takeException(), isNull);
  });

  testWidgets('visual capture - Call Report charts at 1440 light', (
    tester,
  ) async {
    await loadHrmsVisualFonts();
    await runHrmsVisualTest(tester, const Size(1440, 1200), () async {
      await tester.pumpWidget(
        _host(_FakeReportApi(entries: const []), themeMode: ThemeMode.light),
      );
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 80));
      }
      expect(tester.takeException(), isNull);
      await expectLater(
        find.byKey(const ValueKey('call-report-chart-pair')),
        matchesGoldenFile('goldens/hrms/call-report-charts-1440-light.png'),
      );
    });
  });

  testWidgets('visual capture - Call Report charts at 390 dark', (
    tester,
  ) async {
    await runHrmsVisualTest(tester, const Size(390, 1800), () async {
      await tester.pumpWidget(
        _host(_FakeReportApi(entries: const []), themeMode: ThemeMode.dark),
      );
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 80));
      }
      expect(tester.takeException(), isNull);
      await expectLater(
        find.byKey(const ValueKey('call-report-chart-pair')),
        matchesGoldenFile('goldens/hrms/call-report-charts-390-dark.png'),
      );
    });
  });

  // ---------------------------------------------------------------------------
  // `D-400` — the W3 call screens band their gutters on `anvBandFor`
  // (16/20/28 horizontal, 16/24 top, 12/16 bottom), NOT on the `Responsive`
  // mobile-nav switch at 900. 700 and 1000 are the two widths where the old
  // `pageHeaderPadding` / `useMobileNav ? 16 : 24` code disagrees with the
  // contract, so both must stay in this table.
  // ---------------------------------------------------------------------------
  const bandGutterCases = <(double, EdgeInsets)>[
    (320.0, EdgeInsets.fromLTRB(16, 16, 16, 12)),
    (390.0, EdgeInsets.fromLTRB(16, 16, 16, 12)),
    (599.0, EdgeInsets.fromLTRB(16, 16, 16, 12)),
    (600.0, EdgeInsets.fromLTRB(20, 24, 20, 16)),
    (700.0, EdgeInsets.fromLTRB(20, 24, 20, 16)),
    (834.0, EdgeInsets.fromLTRB(20, 24, 20, 16)),
    (1000.0, EdgeInsets.fromLTRB(20, 24, 20, 16)),
    (1023.0, EdgeInsets.fromLTRB(20, 24, 20, 16)),
    (1024.0, EdgeInsets.fromLTRB(28, 24, 28, 16)),
    (1280.0, EdgeInsets.fromLTRB(28, 24, 28, 16)),
  ];

  for (final bandCase in bandGutterCases) {
    final width = bandCase.$1;
    final expectedPadding = bandCase.$2;
    testWidgets('Call report header keeps the D-400 banded call gutter at '
        '${width.toInt()}px', (tester) async {
      tester.view.physicalSize = Size(width, 1800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(_host(_FakeReportApi(entries: const [])));
      // The page runs an entrance animation plus two async loads; a single
      // short pump leaves a pending timer the binding reports at teardown.
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 120));
      }

      // Non-vacuity: a page still on `BrandLoadingView` throws nothing, so
      // prove the report really drew at THIS width before reading geometry.
      expect(
        find.text('Call report'),
        findsOneWidget,
        reason: 'header title missing at ${width.toInt()}px',
      );
      expect(
        find.text('Call mix'),
        findsOneWidget,
        reason: 'report body never loaded at ${width.toInt()}px',
      );
      expect(
        find.text('Calls per day'),
        findsOneWidget,
        reason: 'report body never loaded at ${width.toInt()}px',
      );

      expect(
        tester.widget<Padding>(find.byKey(callReportHeaderKey)).padding,
        expectedPadding,
        reason:
            'D-400 banded call gutter at ${width.toInt()}px — the band '
            'boundaries are 600 and 1024, not the mobile-nav switch at 900',
      );
      expect(tester.takeException(), isNull);
    });
  }
}
