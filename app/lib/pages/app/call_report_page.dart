import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:anvatrix_crm/core/save_bytes.dart';
import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/foundation.dart' show kIsWeb, visibleForTesting;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/auto_refresh.dart';
import '../../core/date_format.dart';
import '../../core/hrms_clay.dart';
import '../../core/responsive.dart';
import '../../core/snackbars.dart';
import '../../core/theme.dart';
import '../../models/call_log_entry.dart';
import '../../models/call_report_summary.dart';
import '../../services/call_audio_player.dart';
import '../../services/call_log_api.dart';
import '../../state/app_state.dart';
import '../../widgets/app_button.dart';
import '../../widgets/app_chip.dart';
import '../../widgets/app_navigation_visual.dart';
import '../../widgets/app_paged_data_table.dart';
import '../../widgets/app_searchable_select.dart';
import '../../widgets/attendance_ui.dart';
import '../../widgets/brand_loading_view.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/employee_label.dart';
import '../../widgets/filter_bar.dart';
import '../../widgets/filter_toolbar.dart';
import '../../widgets/page_header.dart';
import '../../widgets/paged_list_view.dart';
import '../../widgets/stat_grid.dart';
import 'app_shell.dart';

const _kMonths = [
  'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', //
  'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
];

/// Western-grouped integer (1,234). Indian audiences read this fine and it keeps the
/// KPI cards compact.
String _grp(int n) {
  final neg = n < 0;
  final s = n.abs().toString();
  final buf = StringBuffer();
  for (var i = 0; i < s.length; i++) {
    if (i > 0 && (s.length - i) % 3 == 0) buf.write(',');
    buf.write(s[i]);
  }
  return neg ? '-${buf.toString()}' : buf.toString();
}

/// Short count for tight spaces like the donut centre: 178 · 1.2K · 100K · 1.2M.
/// Keeps the figure inside the ring no matter how large the call volume grows.
String _compactCount(int n) {
  if (n < 0) return '0';
  if (n < 1000) return '$n';
  if (n < 1000000) {
    final v = n / 1000;
    return '${v < 10 ? v.toStringAsFixed(1) : v.round()}K';
  }
  if (n < 1000000000) {
    final v = n / 1000000;
    return '${v < 10 ? v.toStringAsFixed(1) : v.round()}M';
  }
  final v = n / 1000000000;
  return '${v < 10 ? v.toStringAsFixed(1) : v.round()}B';
}

String _pctStr(double r) => '${(r * 100).round()}%';

// Owner rule (2026-07-22): every talk-time figure renders as zero-padded hh:mm:ss
// (e.g. `01:03:03`) via the shared [formatDurationHms] — never "1h 3m 3s" style.

String _ymd(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

bool _isRecordableCallType(CallType type) =>
    type == CallType.incoming || type == CallType.outgoing;

/// Date-only IST day for an absolute instant, independent of the viewer device's timezone.
@visibleForTesting
DateTime callReportIstDay(DateTime instant) {
  final ist = callReportIstMoment(instant);
  return DateTime(ist.year, ist.month, ist.day);
}

/// IST wall-clock date and time for an absolute instant. Report filters and
/// server day buckets are fixed to Asia/Kolkata, so visible call timestamps
/// must not drift when an admin opens the report from another device timezone.
@visibleForTesting
DateTime callReportIstMoment(DateTime instant) {
  final ist = instant.toUtc().add(const Duration(hours: 5, minutes: 30));
  return DateTime(
    ist.year,
    ist.month,
    ist.day,
    ist.hour,
    ist.minute,
    ist.second,
    ist.millisecond,
    ist.microsecond,
  );
}

/// Best available call-end instant.
/// Prefer the device hangup clock when the server stored [endedAt]; otherwise
/// fall back to occurred_at + duration (legacy Android DATE + DURATION). A
/// zero-duration call with no stored end has no honest end time.
@visibleForTesting
DateTime? callReportCalculatedEndAt(
  DateTime occurredAt,
  int durationSeconds, {
  DateTime? endedAt,
}) {
  if (endedAt != null) return endedAt;
  if (durationSeconds <= 0) return null;
  return occurredAt.add(Duration(seconds: durationSeconds));
}

/// Default report window: first day of the current IST month through today in IST.
@visibleForTesting
DateTimeRange callReportDefaultIstRange(DateTime instant) {
  final today = callReportIstDay(instant);
  return DateTimeRange(start: DateTime(today.year, today.month, 1), end: today);
}

String _csvRow(Iterable<Object?> cells) =>
    cells.map((cell) => _escapeCsvCell(cell?.toString())).join(',');

/// CSV bytes with a UTF-8 byte-order mark, so Excel opens Indic names
/// correctly instead of guessing a legacy code page.
@visibleForTesting
Uint8List utf8CsvWithBom(String csv) =>
    Uint8List.fromList(utf8.encode('\uFEFF$csv'));

CallStats _sumAgentStats(Iterable<AgentCallSummary> agents) {
  var total = 0;
  var incoming = 0;
  var outgoing = 0;
  var missed = 0;
  var blocked = 0;
  var connected = 0;
  var talkSeconds = 0;
  var eligible = 0;
  var recorded = 0;
  for (final agent in agents) {
    final stats = agent.stats;
    total += stats.total;
    incoming += stats.incoming;
    outgoing += stats.outgoing;
    missed += stats.missed;
    blocked += stats.blocked;
    connected += stats.connected;
    talkSeconds += stats.talkSeconds;
    eligible += stats.eligible;
    recorded += stats.recorded;
  }
  return CallStats(
    total: total,
    incoming: incoming,
    outgoing: outgoing,
    missed: missed,
    blocked: blocked,
    connected: connected,
    talkSeconds: talkSeconds,
    eligible: eligible,
    recorded: recorded,
  );
}

/// Builds the Employee-wise export from the complete filtered summary set,
/// never from the current 50-row table page. When [agents] is supplied, the
/// TOTAL row is recomputed from exactly those visible employees.
@visibleForTesting
String buildEmployeeWiseCallReportCsv(
  CallReportSummary summary, {
  List<AgentCallSummary>? agents,
}) {
  final exportedAgents = agents ?? summary.byAgent;
  final totals = agents == null ? summary.totals : _sumAgentStats(agents);
  final buffer = StringBuffer()
    ..writeln(
      _csvRow([
        'Call report employee-wise',
        '${_ymd(summary.from)} to ${_ymd(summary.to)}',
      ]),
    )
    ..writeln('')
    ..writeln(
      _csvRow([
        'Emp code',
        'Employee',
        'Branch',
        'Total',
        'Incoming',
        'Outgoing',
        'Missed',
        'Blocked',
        'Connected',
        'Connected %',
        'Talk time (hh:mm:ss)',
        'Avg call (hh:mm:ss)',
        'Recorded',
        'Eligible',
      ]),
    );
  for (final agent in exportedAgents) {
    final stats = agent.stats;
    buffer.writeln(
      _csvRow([
        agent.agentEmpCode ?? '',
        agent.agentName,
        agent.branchName ?? '',
        stats.total,
        stats.incoming,
        stats.outgoing,
        stats.missed,
        stats.blocked,
        stats.connected,
        (stats.connectedRate * 100).round(),
        formatDurationHms(stats.talkSeconds),
        formatDurationHms(stats.avgConnectedSeconds),
        stats.recorded,
        stats.eligible,
      ]),
    );
  }
  buffer.writeln(
    _csvRow([
      'TOTAL',
      '',
      '',
      totals.total,
      totals.incoming,
      totals.outgoing,
      totals.missed,
      totals.blocked,
      totals.connected,
      (totals.connectedRate * 100).round(),
      formatDurationHms(totals.talkSeconds),
      formatDurationHms(totals.avgConnectedSeconds),
      totals.recorded,
      totals.eligible,
    ]),
  );
  return buffer.toString();
}

/// Compatibility wrapper retained for parsed-column regression tests.
@visibleForTesting
String buildCallReportCsv(CallReportSummary summary) =>
    buildEmployeeWiseCallReportCsv(summary);

/// Report-tab export mirrors only the visible summary: overall KPIs, calls per
/// day, and the optional branch breakdown. Employee rows belong exclusively to
/// the Employee-wise export.
@visibleForTesting
String buildCallReportSummaryCsv(CallReportSummary summary) {
  final totals = summary.totals;
  final buffer = StringBuffer()
    ..writeln(
      _csvRow([
        'Call report summary',
        '${_ymd(summary.from)} to ${_ymd(summary.to)}',
      ]),
    )
    ..writeln('')
    ..writeln(_csvRow(['Metric', 'Value']))
    ..writeln(_csvRow(['Total calls', totals.total]))
    ..writeln(_csvRow(['Incoming', totals.incoming]))
    ..writeln(_csvRow(['Outgoing', totals.outgoing]))
    ..writeln(_csvRow(['Missed', totals.missed]))
    ..writeln(_csvRow(['Blocked', totals.blocked]))
    ..writeln(
      _csvRow(['Connected rate', '${(totals.connectedRate * 100).round()}%']),
    )
    ..writeln(
      _csvRow(['Total talk time', formatDurationHms(totals.talkSeconds)]),
    )
    ..writeln(
      _csvRow(['Avg call time', formatDurationHms(totals.avgConnectedSeconds)]),
    )
    ..writeln(
      _csvRow([
        'Recording coverage',
        summary.recordingsReady
            ? '${(totals.recordingRate * 100).round()}%'
            : 'N/A',
      ]),
    )
    ..writeln('')
    ..writeln(_csvRow(['Calls per day']))
    ..writeln(
      _csvRow(['Date', 'Total', 'Incoming', 'Outgoing', 'Missed', 'Blocked']),
    );
  for (final day in summary.byDay) {
    buffer.writeln(
      _csvRow([
        _ymd(day.day),
        day.total,
        day.incoming,
        day.outgoing,
        day.missed,
        day.blocked,
      ]),
    );
  }
  if (summary.byBranch.length > 1) {
    buffer
      ..writeln('')
      ..writeln(_csvRow(['Branch-wise']))
      ..writeln(
        _csvRow([
          'Branch',
          'Total',
          'Incoming',
          'Outgoing',
          'Missed',
          'Blocked',
          'Connected rate',
          'Talk time',
          'Recording coverage',
        ]),
      );
    for (final branch in summary.byBranch) {
      final stats = branch.stats;
      buffer.writeln(
        _csvRow([
          branch.branchName,
          stats.total,
          stats.incoming,
          stats.outgoing,
          stats.missed,
          stats.blocked,
          '${(stats.connectedRate * 100).round()}%',
          formatDurationHms(stats.talkSeconds),
          summary.recordingsReady
              ? '${(stats.recordingRate * 100).round()}%'
              : 'N/A',
        ]),
      );
    }
  }
  return buffer.toString();
}

String _escapeCsvCell(String? value) {
  var escaped = value ?? '';
  if (escaped.isNotEmpty) {
    const danger = {0x3D, 0x2B, 0x2D, 0x40, 0x09, 0x0D};
    if (danger.contains(escaped.codeUnitAt(0))) escaped = "'$escaped";
  }
  return '"${escaped.replaceAll('"', '""')}"';
}

String _initials(String name) {
  final parts = name
      .trim()
      .split(RegExp(r'\s+'))
      .where((p) => p.isNotEmpty)
      .toList();
  String f(String s) => s.isEmpty ? '' : s[0].toUpperCase();
  if (parts.isEmpty) return '?';
  if (parts.length == 1) return f(parts.first);
  return '${f(parts.first)}${f(parts.last)}';
}

Color _avatarColor(String s) {
  const palette = [
    AppColors.primary,
    AppColors.secondary,
    AppColors.tertiary,
    AppColors.accentBlue,
    AppColors.accentViolet,
    AppColors.success,
  ];
  var h = 0;
  for (final c in s.codeUnits) {
    h = (h * 31 + c) & 0x7fffffff;
  }
  return palette[h % palette.length];
}

typedef CallReportCsvSaver =
    Future<void> Function({required String name, required Uint8List bytes});

typedef _AllCallsExportScope = ({
  String? agentId,
  String? query,
  String? callType,
  String? durationBucket,
  String? leadState,
  String? recordingState,
});

/// The page header's own padding box, so a test can read the banded call gutter
/// it was given rather than its position on screen (`D-400`).
const Key callReportHeaderKey = ValueKey<String>('call-report-header');

/// Manager / owner Call report. Three tabs:
///  • Report — summary KPIs, call mix, daily trend, and an optional branch breakdown.
///  • Employee-wise — the employee call-performance view.
///  • All calls — the flat, newest-first call log, honouring the same window.
/// Counts come pre-rolled from `GET /v1/calls/report/summary`; the log uses `GET /v1/calls/report`.
/// Role-gated by the router redirect + the backend routes (super_admin/admin = whole tenant,
/// manager = their branch).
class CallReportPage extends StatefulWidget {
  const CallReportPage({super.key, this.api, this.audioFactory, this.csvSaver});

  /// Test seam: an injected [CallLogApi] (else resolved from the provider tree).
  final CallLogApi? api;

  /// Test seam: builds the recording player (else the just_audio-backed one).
  final CallAudioHandle Function()? audioFactory;

  /// Test seam for verifying tab-aware filename/content dispatch without a
  /// platform file-picker. Production uses [saveBytes].
  final CallReportCsvSaver? csvSaver;

  @override
  State<CallReportPage> createState() => _CallReportPageState();
}

class _CallReportPageState extends State<CallReportPage>
    with
        SingleTickerProviderStateMixin,
        WidgetsBindingObserver,
        AutoRefreshMixin {
  CallLogApi get _api => widget.api ?? context.read<CallLogApi>();

  late final TabController _tabs;
  final ValueNotifier<List<FilterSpec>> _allCallsFilters = ValueNotifier(
    const <FilterSpec>[],
  );
  final PagedListController _employeeTableController = PagedListController();
  final TextEditingController _employeeSearchController =
      TextEditingController();
  Timer? _employeeSearchDebounce;
  _AllCallsExportScope? _allCallsExportScope;
  int _activeTab = 0;
  late DateTimeRange _range;
  String? _branchFilter; // branch_id; null = all branches
  String _employeeQuery = '';
  String? _employeeCodeFilter;
  String? _employeeAgentFilter;

  // Branch dropdown options, cached from the most recent UNFILTERED load so they stay
  // populated after a branch is selected (mirrors sync_health_page's _branchOptions idea).
  List<BranchCallSummary> _branchChoices = const [];

  CallReportSummary? _summary;
  bool _loading = true;
  String? _error;
  bool _notMigrated = false;
  bool _exporting = false;

  // Live updates without a manual refresh (Issue 6) via AutoRefreshMixin — same as _AllCallsTab.
  // The analytics (KPI cards / charts) silently re-roll the moment a phone syncs a call or a
  // recording lands, so the CEO view stays current on its own. The silent reload keeps the screen
  // painted (no loader flash) and is skipped while a fetch is already in flight.
  bool _refreshInFlight = false;
  int _summaryGeneration = 0;

  @override
  String? get realtimeResource => 'calls'; // instant push when a phone syncs / a recording lands
  @override
  Future<void> onAutoRefresh() => _loadSummary(silent: true);

  @override
  void initState() {
    super.initState();
    _tabs = TabController(length: 3, vsync: this);
    _tabs.addListener(_handleTabChanged);
    // Default to the CURRENT month (1st → today) rather than a rolling 30-day window —
    // managers read the report month-by-month (Vipin, 2026-06-21). Both boundaries use IST,
    // never the viewer/device timezone, so UTC-month edges cannot drift by a day.
    _range = callReportDefaultIstRange(DateTime.now());
    _loadSummary();
    startAutoRefresh(); // push + poll + refresh-on-resume (AutoRefreshMixin)
  }

  @override
  void dispose() {
    stopAutoRefresh();
    _employeeSearchDebounce?.cancel();
    _tabs.removeListener(_handleTabChanged);
    _tabs.dispose();
    _allCallsFilters.dispose();
    _employeeTableController.dispose();
    _employeeSearchController.dispose();
    super.dispose();
  }

  void _handleTabChanged() {
    if (!mounted || _activeTab == _tabs.index) return;
    setState(() => _activeTab = _tabs.index);
  }

  Future<void> _loadSummary({bool silent = false}) async {
    // A silent (push / poll / resume) refresh keeps the current report painted and never overlaps
    // another fetch — it just swaps the freshly-rolled summary in when it lands. A user-driven load
    // shows the loader.
    if (silent && (_refreshInFlight || _loading)) return;
    final generation = ++_summaryGeneration;
    final from = _ymd(_range.start);
    final to = _ymd(_range.end);
    final branchId = _branchFilter;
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
      final s = await _api.fetchSummary(from: from, to: to, branchId: branchId);
      if (!mounted || generation != _summaryGeneration) return;
      final hadSummary = _summary != null;
      setState(() {
        _summary = s;
        // Keep every branch seen this session in the dropdown, regardless of the active branch/
        // date filter — picking one with no calls in the window just shows an empty report, never
        // a missing option.
        final seen = {for (final b in _branchChoices) b.branchId};
        _branchChoices = [
          ..._branchChoices,
          for (final b in s.byBranch)
            if (b.branchId != null && !seen.contains(b.branchId)) b,
        ];
        _loading = false;
        _refreshInFlight = false;
      });
      if (hadSummary) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _employeeTableController.refresh();
        });
      }
    } on DioException catch (e) {
      if (!mounted || generation != _summaryGeneration) return;
      // A failed SILENT refresh must not blank the painted report — just drop the in-flight flag and
      // wait for the next tick. Only a user-driven load surfaces the error / not-migrated state.
      if (silent) {
        setState(() => _refreshInFlight = false);
        return;
      }
      setState(() {
        _loading = false;
        final data = e.response?.data;
        if (e.response?.statusCode == 503 &&
            data is Map &&
            data['error'] == 'not_migrated') {
          _notMigrated = true;
        } else {
          _error = 'Could not load the report. Please try again.';
        }
      });
    } catch (_) {
      if (!mounted || generation != _summaryGeneration) return;
      if (silent) {
        setState(() => _refreshInFlight = false);
        return;
      }
      setState(() {
        _loading = false;
        _error = 'Could not load the report. Please try again.';
      });
    }
  }

  Future<void> _pickDate() async {
    final today = callReportIstDay(DateTime.now());
    final picked = await showAttendanceDateRangeDialog(
      context: context,
      initialRange: _range,
      firstDate: DateTime(today.year - 3),
      lastDate: today,
      title: 'Report date range',
    );
    if (picked == null || !mounted) return;
    _setReportRange(picked);
  }

  DateTimeRange _reportPresetRange(String value) {
    final today = callReportIstDay(DateTime.now());
    return switch (value) {
      'today' => DateTimeRange(start: today, end: today),
      'last_7_days' => DateTimeRange(
        start: today.subtract(const Duration(days: 6)),
        end: today,
      ),
      'last_30_days' => DateTimeRange(
        start: today.subtract(const Duration(days: 29)),
        end: today,
      ),
      'this_month' => DateTimeRange(
        start: DateTime(today.year, today.month),
        end: today,
      ),
      _ => throw ArgumentError.value(value, 'value', 'Unknown date preset'),
    };
  }

  bool _sameReportRange(DateTimeRange left, DateTimeRange right) =>
      _ymd(left.start) == _ymd(right.start) &&
      _ymd(left.end) == _ymd(right.end);

  String get _reportDateFilterValue {
    for (final preset in const [
      'today',
      'last_7_days',
      'last_30_days',
      'this_month',
    ]) {
      if (_sameReportRange(_range, _reportPresetRange(preset))) return preset;
    }
    return 'selected:${_ymd(_range.start)}:${_ymd(_range.end)}';
  }

  FilterSpec get _allCallsDateFilter {
    final value = _reportDateFilterValue;
    return FilterSpec(
      label: 'Date',
      allLabel: 'Report period',
      value: value,
      icon: Icons.date_range_rounded,
      clearable: false,
      options: [
        const AppSearchableItem<String?>('today', 'Today'),
        const AppSearchableItem<String?>('last_7_days', 'Last 7 days'),
        const AppSearchableItem<String?>('last_30_days', 'Last 30 days'),
        const AppSearchableItem<String?>('this_month', 'This month'),
        if (value.startsWith('selected:'))
          AppSearchableItem<String?>(
            value,
            '${formatDate(_range.start)} - ${formatDate(_range.end)}',
          ),
        const AppSearchableItem<String?>('choose', 'Choose date range...'),
      ],
      onChanged: _selectReportDateFilter,
    );
  }

  void _selectReportDateFilter(String? value) {
    if (value == null || value.startsWith('selected:')) return;
    if (value == 'choose') {
      unawaited(_pickDate());
      return;
    }
    _setReportRange(_reportPresetRange(value));
  }

  void _setReportRange(DateTimeRange range) {
    if (_sameReportRange(_range, range)) return;
    _allCallsFilters.value = const <FilterSpec>[];
    _allCallsExportScope = null;
    setState(() => _range = range);
    _loadSummary();
  }

  void _selectBranch(String? id) {
    if (id == _branchFilter) return;
    _allCallsFilters.value = const <FilterSpec>[];
    _allCallsExportScope = null;
    setState(() => _branchFilter = id);
    _loadSummary();
  }

  Future<void> _saveCsv(String name, Uint8List bytes) async {
    final saver = widget.csvSaver;
    if (saver != null) {
      await saver(name: name, bytes: bytes);
      return;
    }
    await saveBytes(name: name, bytes: bytes, ext: 'csv', mime: 'text/csv');
  }

  Future<void> _exportCsv() async {
    final s = _summary;
    if (_exporting) return;
    if (_activeTab != 2 && (s == null || s.isEmpty)) {
      if (s != null && s.isEmpty) {
        AppSnack.error(context, 'Nothing to export for this period.');
      }
      return;
    }
    final employeeAgents = _activeTab == 1 && s != null
        ? _employeeAgents(s)
        : const <AgentCallSummary>[];
    if (_activeTab == 1 && employeeAgents.isEmpty) {
      AppSnack.error(context, 'No matching employees to export.');
      return;
    }
    setState(() => _exporting = true);
    try {
      late final String name;
      late final Uint8List bytes;
      late final String successMessage;
      switch (_activeTab) {
        case 0:
          name =
              'call-report-summary-${_ymd(_range.start)}_to_${_ymd(_range.end)}';
          bytes = utf8CsvWithBom(buildCallReportSummaryCsv(s!));
          successMessage = 'Report summary exported to CSV.';
          break;
        case 1:
          name =
              'call-report-employee-wise-${_ymd(_range.start)}_to_${_ymd(_range.end)}';
          bytes = utf8CsvWithBom(
            buildEmployeeWiseCallReportCsv(s!, agents: employeeAgents),
          );
          successMessage = 'Employee-wise report exported to CSV.';
          break;
        case 2:
          final scope = _allCallsExportScope;
          name =
              'call-report-all-calls-${_ymd(_range.start)}_to_${_ymd(_range.end)}';
          bytes = await _api.exportReportCsv(
            from: _ymd(_range.start),
            to: _ymd(_range.end),
            branchId: _branchFilter,
            agentId: scope?.agentId,
            q: scope?.query,
            callType: scope?.callType,
            durationBucket: scope?.durationBucket,
            leadState: scope?.leadState,
            recordingState: scope?.recordingState,
          );
          successMessage = 'All calls exported to CSV.';
          break;
        default:
          throw StateError('unknown_call_report_tab');
      }
      await _saveCsv(name, bytes);
      if (mounted) AppSnack.success(context, successMessage);
    } catch (_) {
      if (mounted) {
        AppSnack.error(context, 'Could not export. Please try again.');
      }
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AppShell(
      activeNav: 'call-report',
      floatingActionButton: _compactFloatingAction(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _header(),
          _tabBar(),
          Expanded(
            child: TabBarView(
              controller: _tabs,
              children: [
                _reportTab(),
                _employeeWiseTab(),
                _AllCallsTab(
                  key: ValueKey(
                    '${_ymd(_range.start)}_${_ymd(_range.end)}_${_branchFilter ?? 'all'}',
                  ),
                  api: _api,
                  from: _ymd(_range.start),
                  to: _ymd(_range.end),
                  dateFilter: _allCallsDateFilter,
                  branchId: _branchFilter,
                  onBranchChanged: _selectBranch,
                  audioFactory: widget.audioFactory,
                  onFiltersChanged: (filters) {
                    if (mounted) _allCallsFilters.value = filters;
                  },
                  onExportScopeChanged: (scope) {
                    if (mounted) _allCallsExportScope = scope;
                  },
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget? _compactFloatingAction() {
    if (_activeTab == 2) {
      if (!context.useCompactDataFilters) return null;
      return ValueListenableBuilder<List<FilterSpec>>(
        valueListenable: _allCallsFilters,
        builder: (context, filters, _) => filters.isEmpty
            ? const SizedBox.shrink()
            : FilterFab(
                filters: filters,
                heroTag: 'call-report-all-calls-filter-fab',
              ),
      );
    }
    if (_activeTab == 1 && context.useCompactDataFilters) {
      final summary = _summary;
      if (summary == null) return null;
      return FilterFab(
        filters: _employeeFilterSpecs(summary, includeDate: true),
        heroTag: 'call-report-employee-wise-filter-fab',
      );
    }
    if (context.isCompact) {
      return AppButton(
        label: 'Select date range',
        icon: Icons.date_range_rounded,
        forceIconOnly: true,
        onPressed: _pickDate,
      );
    }
    return null;
  }

  Widget _header() {
    final colors = context.colors;
    final title = AppPageVisualTitle(
      child: Text(
        'Call report',
        style: TextStyle(
          color: colors.textPrimary,
          fontSize: context.pageTitleSize,
          fontWeight: FontWeight.w800,
        ),
      ),
    );
    return Padding(
      key: callReportHeaderKey,
      // `75:326` pads 24/28, `80:393` 24/20, `600:21351` 16 (`D-400`).
      padding: context.callHeaderPadding,
      // Desktop: the date / branch / Export filters sit on the RIGHT of the title
      // row (product direction). Mobile keeps the title with the filters stacked
      // below so a phone header doesn't try to cram everything onto one line.
      child: context.isCompact
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                title,
                const SizedBox(height: AppSpacing.md),
                _filterBar(),
              ],
            )
          : PageHeaderRow(
              title: title,
              actions: _filterActions(),
              showPageVisual: false,
            ),
    );
  }

  Widget _filterBar() {
    return Wrap(
      spacing: AppSpacing.sm,
      runSpacing: AppSpacing.sm,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: _filterActions(compact: true),
    );
  }

  /// The page-level filter pills (date range, branch, Export). [compact] shrinks
  /// the Export pill to icon-only for the phone header.
  List<Widget> _filterActions({bool compact = false}) {
    return [
      // Report and Employee-wise use the shared period navigation. All Calls
      // owns the same date and branch values inside its table headers / one FAB.
      if (_activeTab != 2 && !compact)
        _tappablePill(
          Icons.date_range_rounded,
          'Report period: ${_rangeLabel()}',
          _pickDate,
        ),
      if (_activeTab == 0 &&
          _branchChoices.where((b) => b.branchId != null).length > 1)
        _branchDropdown(compact: compact),
      _tappablePill(
        Icons.download_rounded,
        _exporting ? 'Exporting…' : _exportActionLabel,
        _exporting ? null : _exportCsv,
        iconOnly: compact,
      ),
    ];
  }

  String get _exportActionLabel => switch (_activeTab) {
    0 => 'Export summary CSV',
    1 => 'Export employee CSV',
    2 => 'Export calls CSV',
    _ => 'Export CSV',
  };

  String _rangeLabel() {
    final a = _range.start;
    final b = _range.end;
    final sameYear = a.year == b.year;
    String d(DateTime x, {bool year = false}) =>
        '${x.day} ${_kMonths[x.month - 1]}${year ? ' ${x.year}' : ''}';
    return '${d(a, year: !sameYear)} – ${d(b, year: true)}';
  }

  Widget _branchDropdown({required bool compact}) {
    return SizedBox(
      width: compact ? 190 : 220,
      child: AppSearchableSelect<String?>(
        value: _branchFilter,
        label: 'Branch',
        showLabel: false,
        minTriggerHeight: 38,
        menuMinWidth: 240,
        compactIconBoxed: false,
        icon: Icons.apartment_outlined,
        searchHint: 'Search branches',
        items: [
          const AppSearchableItem<String?>(
            null,
            'All branches',
            key: ValueKey('call-report-branch-option-all'),
          ),
          for (final branch in _branchChoices)
            if (branch.branchId != null)
              AppSearchableItem<String?>(
                branch.branchId,
                branch.branchName,
                key: ValueKey('call-report-branch-option-${branch.branchId}'),
              ),
        ],
        onChanged: _selectBranch,
        onClear: _branchFilter == null ? null : () => _selectBranch(null),
      ),
    );
  }

  Widget _tabBar() {
    final colors = context.colors;
    return Container(
      margin: EdgeInsets.fromLTRB(
        context.callGutterX,
        AppSpacing.sm,
        context.callGutterX,
        0,
      ),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: colors.softBorder)),
      ),
      child: TabBar(
        controller: _tabs,
        isScrollable: true,
        tabAlignment: TabAlignment.start,
        labelColor: AppColors.primary,
        unselectedLabelColor: colors.textSecondary,
        indicatorColor: AppColors.primary,
        labelStyle: const TextStyle(fontSize: 14, fontWeight: FontWeight.w800),
        unselectedLabelStyle: const TextStyle(
          fontSize: 14,
          fontWeight: FontWeight.w700,
        ),
        tabs: const [
          Tab(text: 'Report'),
          Tab(text: 'Employee-wise'),
          Tab(text: 'All calls'),
        ],
      ),
    );
  }

  // -------------------------------------------------------------------------
  // Report tab
  // -------------------------------------------------------------------------

  Widget _reportTab() {
    if (_loading && _summary == null) return const BrandLoadingView();
    if (_error != null) {
      return EmptyState(
        icon: Icons.error_outline_rounded,
        title: 'Couldn’t load the report',
        message: _error!,
        actionLabel: 'Retry',
        onAction: _loadSummary,
      );
    }
    if (_notMigrated) {
      return const EmptyState(
        icon: Icons.cloud_sync_outlined,
        title: 'Call sync isn’t set up yet',
        message: 'This lights up once your agents start syncing their calls.',
      );
    }
    final s = _summary;
    if (s == null) return const SizedBox.shrink();
    return RefreshIndicator(
      onRefresh: _loadSummary,
      child: ListView(
        padding: EdgeInsets.fromLTRB(
          context.callGutterX,
          AppSpacing.md,
          context.callGutterX,
          context.callPadY,
        ),
        children: [
          if (s.isEmpty) ...[
            const SizedBox(height: 48),
            const EmptyState(
              title: 'No calls in this period',
              message: 'Try a wider date range or a different branch.',
            ),
          ] else ...[
            _kpiGrid(s),
            const SizedBox(height: AppSpacing.lg),
            _chartsRow(s),
            const SizedBox(height: AppSpacing.lg),
            if (s.byBranch.length > 1) ...[_branchSection(s)],
          ],
        ],
      ),
    );
  }

  List<FilterSpec> _employeeFilterSpecs(
    CallReportSummary summary, {
    bool includeDate = false,
  }) {
    final codes = <String>{
      for (final agent in summary.byAgent)
        if ((agent.agentEmpCode ?? '').trim().isNotEmpty)
          agent.agentEmpCode!.trim(),
    }.toList()..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    final agents = [...summary.byAgent]
      ..sort(
        (a, b) =>
            a.agentName.toLowerCase().compareTo(b.agentName.toLowerCase()),
      );
    final branches = _branchChoices
        .where((branch) => branch.branchId != null)
        .toList();

    return [
      if (codes.isNotEmpty)
        FilterSpec(
          label: 'Emp code',
          allLabel: 'All employee codes',
          icon: Icons.badge_outlined,
          value: _employeeCodeFilter,
          options: [
            for (final code in codes) AppSearchableItem<String?>(code, code),
          ],
          onChanged: (value) => setState(() => _employeeCodeFilter = value),
        ),
      FilterSpec(
        label: 'Employee',
        allLabel: 'All employees',
        icon: Icons.person_outline_rounded,
        value: _employeeAgentFilter,
        options: [
          for (final agent in agents)
            AppSearchableItem<String?>(
              agent.agentId,
              agent.agentName,
              searchText:
                  '${agent.agentEmpCode ?? ''} ${agent.branchName ?? ''}',
            ),
        ],
        onChanged: (value) => setState(() => _employeeAgentFilter = value),
      ),
      if (branches.length > 1)
        FilterSpec(
          label: 'Branch',
          allLabel: 'All branches',
          icon: Icons.apartment_outlined,
          value: _branchFilter,
          options: [
            for (final branch in branches)
              AppSearchableItem<String?>(branch.branchId, branch.branchName),
          ],
          onChanged: _selectBranch,
        ),
      if (includeDate) _allCallsDateFilter,
    ];
  }

  List<AgentCallSummary> _employeeAgents(CallReportSummary summary) {
    final query = _employeeQuery.trim().toLowerCase();
    final rows = summary.byAgent.where((agent) {
      if (_employeeCodeFilter != null &&
          agent.agentEmpCode?.trim() != _employeeCodeFilter) {
        return false;
      }
      if (_employeeAgentFilter != null &&
          agent.agentId != _employeeAgentFilter) {
        return false;
      }
      if (_branchFilter != null && agent.branchId != _branchFilter) {
        return false;
      }
      if (query.isEmpty) return true;
      return agent.agentName.toLowerCase().contains(query) ||
          (agent.agentEmpCode ?? '').toLowerCase().contains(query) ||
          (agent.branchName ?? '').toLowerCase().contains(query);
    }).toList();

    return rows;
  }

  void _clearEmployeeFilters() {
    _employeeSearchDebounce?.cancel();
    _employeeSearchController.clear();
    setState(() {
      _employeeQuery = '';
      _employeeCodeFilter = null;
      _employeeAgentFilter = null;
    });
    if (_branchFilter != null) _selectBranch(null);
  }

  Widget _employeeSearchToolbar(
    CallReportSummary summary, {
    required bool compact,
  }) {
    return FilterToolbar(
      searchController: _employeeSearchController,
      searchHint: 'Search by employee, code or branch',
      // Debounced like every sibling search — an undebounced query is part of
      // the table refreshKey, so each keystroke would flash the loader.
      onSearchChanged: (value) {
        _employeeSearchDebounce?.cancel();
        _employeeSearchDebounce = Timer(const Duration(milliseconds: 350), () {
          if (!mounted || _employeeQuery == value) return;
          setState(() => _employeeQuery = value);
        });
      },
      filters: _employeeFilterSpecs(summary),
      onClearAll: _clearEmployeeFilters,
      externalCompactFilterTrigger: compact,
    );
  }

  Widget _employeeWiseTab() {
    if (_loading && _summary == null) return const BrandLoadingView();
    if (_error != null) {
      return EmptyState(
        icon: Icons.error_outline_rounded,
        title: 'Couldn’t load employee-wise report',
        message: _error!,
        actionLabel: 'Retry',
        onAction: _loadSummary,
      );
    }
    final s = _summary;
    if (_notMigrated || s == null) {
      return const EmptyState(
        title: 'No employee call activity',
        message: 'Employee-wise call totals will appear as calls are synced.',
      );
    }
    if (s.byAgent.isEmpty) {
      final constrained = _branchFilter != null;
      return EmptyState(
        title: constrained
            ? 'No matching employees'
            : 'No employee call activity',
        message: constrained
            ? 'Try another branch or report period.'
            : 'Employee-wise call totals will appear as calls are synced.',
        actionLabel: constrained ? 'Clear filters' : null,
        onAction: constrained ? _clearEmployeeFilters : null,
      );
    }
    final useTable = context.useDataTable;
    final agents = _employeeAgents(s);
    return RefreshIndicator(
      onRefresh: _loadSummary,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: useTable
            ? const EdgeInsets.only(top: AppSpacing.md)
            : EdgeInsets.symmetric(
                horizontal: context.callGutterX,
                vertical: context.callPadY,
              ),
        children: [
          if (useTable)
            _employeeWiseTable(s, agents)
          else ...[
            _employeeSearchToolbar(s, compact: true),
            const SizedBox(height: AppSpacing.md),
            if (agents.isEmpty)
              EmptyState(
                embedded: true,
                title: 'No matching employees',
                message: 'Try another employee search or filter.',
                actionLabel: 'Clear filters',
                onAction: _clearEmployeeFilters,
              )
            else
              _agentSection(s, agents: agents),
          ],
        ],
      ),
    );
  }

  Widget _kpiGrid(CallReportSummary s) {
    final t = s.totals;
    final cards = <Widget>[
      AttendanceStatCard(
        label: 'Total calls',
        value: _grp(t.total),
        color: AppColors.primary,
        icon: Icons.phone_in_talk_rounded,
      ),
      AttendanceStatCard(
        label: 'Incoming',
        value: _grp(t.incoming),
        color: AppColors.accentBlue,
        icon: Icons.call_received_rounded,
      ),
      AttendanceStatCard(
        label: 'Outgoing',
        value: _grp(t.outgoing),
        color: AppColors.success,
        icon: Icons.call_made_rounded,
      ),
      AttendanceStatCard(
        label: 'Missed',
        value: _grp(t.missed),
        color: AppColors.error,
        icon: Icons.call_missed_rounded,
      ),
      AttendanceStatCard(
        label: 'Blocked',
        value: _grp(t.blocked),
        color: AppColors.warning,
        icon: Icons.block,
      ),
      AttendanceStatCard(
        label: 'Connected rate',
        value: _pctStr(t.connectedRate),
        color: AppColors.success,
        icon: Icons.check_circle_outline_rounded,
      ),
      AttendanceStatCard(
        label: 'Total talk time',
        value: formatDurationHms(t.talkSeconds),
        color: AppColors.accentViolet,
        icon: Icons.timer_outlined,
      ),
      AttendanceStatCard(
        label: 'Avg call time',
        value: formatDurationHms(t.avgConnectedSeconds),
        color: AppColors.tertiary,
        icon: Icons.av_timer_rounded,
      ),
      AttendanceStatCard(
        label: 'Recording coverage',
        value: s.recordingsReady ? _pctStr(t.recordingRate) : 'N/A',
        color: AppColors.warning,
        icon: Icons.mic_none_rounded,
      ),
    ];
    // 2-up on a phone (was 1 stacked), 3-up tablet, 4-up desktop.
    return StatGrid(spacing: AppSpacing.md, children: cards);
  }

  Widget _chartsRow(CallReportSummary s) {
    return LayoutBuilder(
      builder: (context, constraints) {
        // Narrow phones stack the donut and legend, so they reserve a little
        // more body room. Both panels still share one explicit height.
        final panelHeight = constraints.maxWidth < 360 ? 318.0 : 276.0;
        final bodyHeight = panelHeight - 82;
        return RepaintBoundary(
          key: const ValueKey('call-report-chart-pair'),
          child: AttendanceResponsiveRow(
            breakpoint: 820,
            children: [
              SizedBox(
                key: const ValueKey('call-report-call-mix-panel'),
                height: panelHeight,
                child: AttendanceCard(
                  title: 'Call mix',
                  trailing: _chartCountChip('${_grp(s.totals.total)} total'),
                  padding: const EdgeInsets.all(AppSpacing.md),
                  child: SizedBox(
                    height: bodyHeight,
                    child: Center(child: _DonutChart(stats: s.totals)),
                  ),
                ),
              ),
              SizedBox(
                key: const ValueKey('call-report-calls-per-day-panel'),
                height: panelHeight,
                child: AttendanceCard(
                  title: 'Calls per day',
                  trailing: _chartCountChip('${s.byDay.length} active days'),
                  padding: const EdgeInsets.all(AppSpacing.md),
                  child: SizedBox(
                    height: bodyHeight,
                    child: _DayBars(days: s.byDay, from: s.from, to: s.to),
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _chartCountChip(String label) {
    final colors = context.colors;
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.sm,
        vertical: 4,
      ),
      decoration: BoxDecoration(
        color: context.isHrmsClay
            ? context.hrmsClay.recessed
            : colors.surfaceMuted,
        borderRadius: BorderRadius.circular(AppRadius.pill),
        border: Border.all(
          color: context.isHrmsClay
              ? context.hrmsClay.border
              : colors.softBorder,
        ),
      ),
      child: Text(
        label,
        style: TextStyle(
          color: colors.textSecondary,
          fontSize: 11,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }

  Widget _branchSection(CallReportSummary s) {
    return _listCard(
      title: 'Branch-wise',
      trailing: _countChip('${s.byBranch.length}'),
      rows: [for (final b in s.byBranch) _branchRow(b)],
    );
  }

  Widget _agentSection(CallReportSummary s, {List<AgentCallSummary>? agents}) {
    final visibleAgents = agents ?? s.byAgent;
    return _listCard(
      title: 'Agent-wise',
      trailing: _countChip('${visibleAgents.length}'),
      rows: [for (final a in visibleAgents) _agentRow(a)],
    );
  }

  Widget _employeeWiseTable(
    CallReportSummary s,
    List<AgentCallSummary> agents,
  ) {
    final filters = {
      for (final filter in _employeeFilterSpecs(s)) filter.label: filter,
    };
    final filtered =
        _employeeQuery.trim().isNotEmpty ||
        _employeeCodeFilter != null ||
        _employeeAgentFilter != null ||
        _branchFilter != null;
    return AppPagedDataTable<AgentCallSummary>(
      key: const ValueKey('call-report-employee-wise-table'),
      controller: _employeeTableController,
      refreshKey: (
        _range.start,
        _range.end,
        _branchFilter,
        _employeeQuery,
        _employeeCodeFilter,
        _employeeAgentFilter,
      ),
      pageSize: 50,
      naturalHeight: true,
      minTableWidth: 1660,
      fetch: (page, limit) async {
        final start = (page - 1) * limit;
        final rows = start >= agents.length
            ? const <AgentCallSummary>[]
            : agents.sublist(start, math.min(start + limit, agents.length));
        return PagedResult(rows, agents.length);
      },
      controlBand: _employeeSearchToolbar(s, compact: false),
      columnFilters: {
        0: ?filters['Emp code'],
        1: filters['Employee']!,
        2: ?filters['Branch'],
      },
      emptyBuilder: (_) => EmptyState(
        embedded: true,
        title: filtered ? 'No matching employees' : 'No employee call activity',
        message: filtered
            ? 'Try another employee search or filter.'
            : 'Employee-wise call totals will appear as calls are synced.',
        actionLabel: filtered ? 'Clear filters' : null,
        onAction: filtered ? _clearEmployeeFilters : null,
      ),
      columns: const [
        DataColumn(label: Text('EMP CODE')),
        DataColumn(label: Text('EMPLOYEE')),
        DataColumn(label: Text('BRANCH')),
        DataColumn(label: Text('TOTAL CALLS'), numeric: true),
        DataColumn(label: Text('INCOMING'), numeric: true),
        DataColumn(label: Text('OUTGOING'), numeric: true),
        DataColumn(label: Text('MISSED'), numeric: true),
        DataColumn(label: Text('BLOCKED'), numeric: true),
        DataColumn(label: Text('CONNECTED'), numeric: true),
        DataColumn(label: Text('TOTAL TALK TIME'), numeric: true),
        DataColumn(label: Text('AVG TALK TIME'), numeric: true),
        DataColumn(label: Text('CONNECTED %'), numeric: true),
      ],
      cellsBuilder: (context, agent, _) {
        final stats = agent.stats;
        final code = agent.agentEmpCode?.trim();
        return [
          DataCell(
            code == null || code.isEmpty
                ? const Text('—')
                : EmployeeCodeChip(code, dense: true),
          ),
          DataCell(_employeeTableText(agent.agentName, width: 180)),
          DataCell(_employeeTableText(agent.branchName, width: 160)),
          DataCell(Text(_grp(stats.total))),
          DataCell(Text(_grp(stats.incoming))),
          DataCell(Text(_grp(stats.outgoing))),
          DataCell(Text(_grp(stats.missed))),
          DataCell(Text(_grp(stats.blocked))),
          DataCell(Text(_grp(stats.connected))),
          DataCell(Text(formatDurationHms(stats.talkSeconds))),
          DataCell(Text(formatDurationHms(stats.avgConnectedSeconds))),
          DataCell(Text(_pctStr(stats.connectedRate))),
        ];
      },
    );
  }

  Widget _employeeTableText(String? value, {required double width}) {
    final normalized = value?.trim();
    final text = normalized == null || normalized.isEmpty ? '—' : normalized;
    return SizedBox(
      width: width,
      child: Tooltip(
        message: text,
        child: Text(text, maxLines: 1, overflow: TextOverflow.ellipsis),
      ),
    );
  }

  Widget _listCard({
    required String title,
    Widget? trailing,
    required List<Widget> rows,
  }) {
    final colors = context.colors;
    final children = <Widget>[];
    for (var i = 0; i < rows.length; i++) {
      if (i > 0) {
        children.add(
          Divider(height: 1, thickness: 1, color: colors.softBorder),
        );
      }
      children.add(rows[i]);
    }
    return AttendanceCard(
      title: title,
      trailing: trailing,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: children,
      ),
    );
  }

  Widget _countChip(String label) {
    final colors = context.colors;
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.sm,
        vertical: 3,
      ),
      decoration: BoxDecoration(
        color: colors.surfaceMuted.withValues(alpha: 0.7),
        borderRadius: BorderRadius.circular(AppRadius.pill),
        border: Border.all(color: colors.softBorder),
      ),
      child: Text(
        label,
        style: TextStyle(
          color: colors.textSecondary,
          fontSize: 12,
          fontWeight: FontWeight.w800,
        ),
      ),
    );
  }

  Widget _branchRow(BranchCallSummary b) {
    final colors = context.colors;
    final st = b.stats;
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.lg,
        vertical: AppSpacing.md,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Icon(
                Icons.apartment_rounded,
                size: 18,
                color: AppColors.primary,
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Text(
                  b.branchName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: colors.textPrimary,
                    fontSize: 14,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              Text(
                _grp(st.total),
                style: TextStyle(
                  color: colors.textPrimary,
                  fontSize: 15,
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(width: 4),
              Text(
                'calls',
                style: TextStyle(color: colors.textTertiary, fontSize: 11),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.sm),
          _proportionBar(st),
          const SizedBox(height: AppSpacing.sm),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              _dotStat('Incoming', st.incoming, AppColors.accentBlue),
              _dotStat('Outgoing', st.outgoing, AppColors.success),
              _dotStat('Missed', st.missed, AppColors.error),
              _dotStat('Blocked', st.blocked, AppColors.warning),
              _dotStat(
                'Talk ${formatDurationHms(st.talkSeconds)}',
                null,
                AppColors.accentViolet,
              ),
            ],
          ),
        ],
      ),
    );
  }

  bool _canOpenCrmDashboard(BuildContext context) {
    final role = context.read<AppState>().currentUser?.role ?? '';
    return role == 'super_admin' || role == 'admin';
  }

  Widget _agentRow(AgentCallSummary a) {
    final colors = context.colors;
    final st = a.stats;
    final avatar = _avatarColor(a.agentName);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Material(
          color: Colors.transparent,
          child: InkWell(
            // 21-Dec-2026: owner/admin open that person's CRM dashboard from here.
            onTap: _canOpenCrmDashboard(context)
                ? () => context.go('/app/crm-performance/user/${a.agentId}')
                : null,
            child: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: AppSpacing.lg,
                vertical: AppSpacing.md,
              ),
              child: Row(
                children: [
                  Container(
                    width: 40,
                    height: 40,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: avatar.withValues(
                        alpha: colors.isDark ? 0.24 : 0.14,
                      ),
                      borderRadius: BorderRadius.circular(AppRadius.md),
                    ),
                    child: Text(
                      _initials(a.agentName),
                      style: TextStyle(
                        color: avatar,
                        fontSize: 14,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                  const SizedBox(width: AppSpacing.md),
                  Expanded(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        // §1.1.12 — employee identity: code + name together.
                        Row(
                          children: [
                            Flexible(
                              child: Text(
                                a.agentName,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: colors.textPrimary,
                                  fontSize: 14.5,
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                            ),
                            if ((a.agentEmpCode ?? '').trim().isNotEmpty) ...[
                              const SizedBox(width: AppSpacing.xs),
                              EmployeeCodeChip(a.agentEmpCode, dense: true),
                            ],
                          ],
                        ),
                        if (a.branchName != null) ...[
                          const SizedBox(height: 2),
                          Text(
                            a.branchName!,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: colors.textTertiary,
                              fontSize: 11.5,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(width: AppSpacing.sm),
                  Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Text(
                        _grp(st.total),
                        style: TextStyle(
                          color: colors.textPrimary,
                          fontSize: 15,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      Text(
                        'calls',
                        style: TextStyle(
                          color: colors.textTertiary,
                          fontSize: 10.5,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.lg,
            0,
            AppSpacing.lg,
            AppSpacing.md,
          ),
          child: _agentDetail(a),
        ),
      ],
    );
  }

  Widget _agentDetail(AgentCallSummary a) {
    final st = a.stats;
    final tiles = <Widget>[
      _detailTile(
        'Total calls',
        _grp(st.total),
        AppColors.primary,
        Icons.phone_in_talk_outlined,
      ),
      _detailTile(
        'Total incoming',
        _grp(st.incoming),
        AppColors.accentBlue,
        Icons.call_received_rounded,
      ),
      _detailTile(
        'Total outgoing',
        _grp(st.outgoing),
        AppColors.success,
        Icons.call_made_rounded,
      ),
      _detailTile(
        'Total missed calls',
        _grp(st.missed),
        AppColors.error,
        Icons.call_missed_rounded,
      ),
      _detailTile(
        'Total blocked calls',
        _grp(st.blocked),
        AppColors.warning,
        Icons.block,
      ),
      _detailTile(
        'Total connected',
        _grp(st.connected),
        AppColors.success,
        Icons.check_circle_outline_rounded,
      ),
      _detailTile(
        'Total talk time',
        formatDurationHms(st.talkSeconds),
        AppColors.accentViolet,
        Icons.timer_outlined,
      ),
      _detailTile(
        'Avg talk time',
        formatDurationHms(st.avgConnectedSeconds),
        AppColors.warning,
        Icons.av_timer_rounded,
      ),
      _detailTile(
        'Connected %',
        _pctStr(st.connectedRate),
        AppColors.tertiary,
        Icons.percent_rounded,
      ),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _proportionBar(st),
        const SizedBox(height: AppSpacing.md),
        LayoutBuilder(
          builder: (context, c) {
            final cols = c.maxWidth >= 560 ? 3 : 2;
            const gap = AppSpacing.sm;
            final w = (c.maxWidth - gap * (cols - 1)) / cols;
            return Wrap(
              spacing: gap,
              runSpacing: gap,
              children: [for (final t in tiles) SizedBox(width: w, child: t)],
            );
          },
        ),
      ],
    );
  }

  Widget _detailTile(String label, String value, Color color, IconData icon) {
    final colors = context.colors;
    return HrmsClaySurface(
      compact: true,
      accent: color,
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.md,
        vertical: AppSpacing.sm,
      ),
      child: Row(
        children: [
          Icon(icon, size: 16, color: color),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  value,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: colors.textPrimary,
                    fontSize: 14,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                Text(
                  label,
                  style: TextStyle(color: colors.textSecondary, fontSize: 11),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _proportionBar(CallStats st) {
    final colors = context.colors;
    final total = st.incoming + st.outgoing + st.missed + st.blocked;
    if (total == 0) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(AppRadius.pill),
        child: SizedBox(
          height: 8,
          child: ColoredBox(color: colors.surfaceMuted),
        ),
      );
    }
    return ClipRRect(
      borderRadius: BorderRadius.circular(AppRadius.pill),
      child: SizedBox(
        height: 8,
        child: Row(
          children: [
            if (st.incoming > 0)
              Expanded(
                flex: st.incoming,
                child: const ColoredBox(color: AppColors.accentBlue),
              ),
            if (st.outgoing > 0)
              Expanded(
                flex: st.outgoing,
                child: const ColoredBox(color: AppColors.success),
              ),
            if (st.missed > 0)
              Expanded(
                flex: st.missed,
                child: const ColoredBox(color: AppColors.error),
              ),
            if (st.blocked > 0)
              Expanded(
                flex: st.blocked,
                child: const ColoredBox(color: AppColors.warning),
              ),
          ],
        ),
      ),
    );
  }

  Widget _dotStat(String label, int? count, Color color) {
    final colors = context.colors;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(AppRadius.pill),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 7,
            height: 7,
            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
          ),
          const SizedBox(width: 6),
          Text(
            count == null ? label : '$label ${_grp(count)}',
            style: TextStyle(
              color: colors.textSecondary,
              fontSize: 11.5,
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
      ),
    );
  }

  // -------------------------------------------------------------------------
  // Pills
  // -------------------------------------------------------------------------

  Widget _pillBox(IconData icon, String label, {bool dropdown = false}) {
    final colors = context.colors;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(AppRadius.pill),
        border: Border.all(color: colors.border),
        boxShadow: colors.isDark ? null : AppShadow.sm,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 16, color: AppColors.primary),
          const SizedBox(width: 8),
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
          if (dropdown) ...[
            const SizedBox(width: 4),
            Icon(
              Icons.keyboard_arrow_down_rounded,
              size: 18,
              color: colors.textTertiary,
            ),
          ],
        ],
      ),
    );
  }

  Widget _tappablePill(
    IconData icon,
    String label,
    VoidCallback? onTap, {
    bool iconOnly = false,
  }) {
    final colors = context.colors;
    return Opacity(
      opacity: onTap == null ? 0.6 : 1,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(AppRadius.pill),
          child: iconOnly
              // Compact toolbar density on mobile: a small icon square (tooltip
              // carries the label).
              ? Tooltip(
                  message: label,
                  child: Container(
                    width: 38,
                    height: 38,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: colors.surface,
                      borderRadius: BorderRadius.circular(AppRadius.pill),
                      border: Border.all(color: colors.border),
                    ),
                    child: Icon(icon, size: 18, color: colors.textPrimary),
                  ),
                )
              : _pillBox(icon, label),
        ),
      ),
    );
  }
}

// ===========================================================================
// Call mix — donut
// ===========================================================================

class _DonutChart extends StatelessWidget {
  const _DonutChart({required this.stats});

  final CallStats stats;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final directionalTotal =
        stats.incoming + stats.outgoing + stats.missed + stats.blocked;
    final segments = <(String, int, Color)>[
      ('Incoming', stats.incoming, AppColors.accentBlue),
      ('Outgoing', stats.outgoing, AppColors.secondary),
      ('Missed', stats.missed, AppColors.error),
      if (stats.blocked > 0) ('Blocked', stats.blocked, AppColors.warning),
    ];
    final total = math.max(stats.total, directionalTotal);
    const chartSize = 116.0;
    final chart = Semantics(
      label:
          'Call mix. $total total calls, ${stats.incoming} incoming, '
          '${stats.outgoing} outgoing, ${stats.missed} missed'
          '${stats.blocked > 0 ? ', ${stats.blocked} blocked' : ''}.',
      child: SizedBox(
        key: const ValueKey('call-report-call-mix-donut'),
        width: chartSize,
        height: chartSize,
        child: Stack(
          alignment: Alignment.center,
          children: [
            CustomPaint(
              size: const Size.square(chartSize),
              painter: _DonutPainter([
                for (final s in segments) (s.$2.toDouble(), s.$3),
              ], colors.softBorder),
            ),
            SizedBox(
              width: 74,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      _compactCount(total),
                      style: TextStyle(
                        color: colors.textPrimary,
                        fontSize: context.prominentValueSize,
                        fontWeight: FontWeight.w800,
                        letterSpacing: -0.5,
                      ),
                    ),
                  ),
                  Text(
                    'calls',
                    style: TextStyle(color: colors.textSecondary, fontSize: 11),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
    final legend = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (var index = 0; index < segments.length; index++) ...[
          _legend(
            context,
            segments[index].$1,
            segments[index].$2,
            segments[index].$3,
            total,
          ),
          if (index < segments.length - 1) const SizedBox(height: 8),
        ],
      ],
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth < 276) {
          return Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              chart,
              const SizedBox(height: AppSpacing.sm),
              legend,
            ],
          );
        }
        return Align(
          alignment: Alignment.center,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 480),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                chart,
                const SizedBox(width: AppSpacing.lg),
                Expanded(child: legend),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _legend(
    BuildContext context,
    String label,
    int count,
    Color color,
    int total,
  ) {
    final colors = context.colors;
    final pct = total == 0 ? 0 : (count / total * 100).round();
    return Row(
      children: [
        Container(
          width: 10,
          height: 10,
          decoration: BoxDecoration(
            color: color,
            borderRadius: BorderRadius.circular(3),
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            label,
            style: TextStyle(
              color: colors.textSecondary,
              fontSize: 12.5,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
        Text(
          _grp(count),
          style: TextStyle(
            color: colors.textPrimary,
            fontSize: 12.5,
            fontWeight: FontWeight.w800,
          ),
        ),
        const SizedBox(width: 6),
        Text(
          '$pct%',
          style: TextStyle(
            color: colors.textTertiary,
            fontSize: 11.5,
            fontWeight: FontWeight.w700,
          ),
        ),
      ],
    );
  }
}

class _DonutPainter extends CustomPainter {
  _DonutPainter(this.segments, this.trackColor);

  final List<(double, Color)> segments;
  final Color trackColor;

  @override
  void paint(Canvas canvas, Size size) {
    const stroke = 16.0;
    final inset = stroke / 2 + 2;
    final rect = Rect.fromLTWH(
      inset,
      inset,
      size.width - 2 * inset,
      size.height - 2 * inset,
    );
    final total = segments.fold<double>(0, (p, s) => p + s.$1);

    final track = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke
      ..color = trackColor;
    canvas.drawArc(rect, 0, 2 * math.pi, false, track);

    if (total <= 0) return;
    const gap = 0.05;
    var start = -math.pi / 2;
    for (final s in segments) {
      if (s.$1 <= 0) continue;
      final sweep = (s.$1 / total) * (2 * math.pi);
      final paint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = stroke
        ..strokeCap = StrokeCap.round
        ..color = s.$2;
      final pad = sweep > gap ? gap / 2 : 0.0;
      canvas.drawArc(rect, start + pad, sweep - pad * 2, false, paint);
      start += sweep;
    }
  }

  @override
  bool shouldRepaint(covariant _DonutPainter oldDelegate) {
    if (oldDelegate.trackColor != trackColor ||
        oldDelegate.segments.length != segments.length) {
      return true;
    }
    for (var i = 0; i < segments.length; i++) {
      if (oldDelegate.segments[i] != segments[i]) return true;
    }
    return false;
  }
}

// ===========================================================================
// Calls per day — total-call trend bars
// ===========================================================================

class _DayBars extends StatelessWidget {
  const _DayBars({required this.days, required this.from, required this.to});

  final List<DayCallSummary> days;
  final DateTime from;
  final DateTime to;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    if (days.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.bar_chart_rounded, size: 30, color: colors.textTertiary),
            const SizedBox(height: AppSpacing.sm),
            Text(
              'No daily activity',
              style: TextStyle(
                color: colors.textSecondary,
                fontSize: 12,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ),
      );
    }
    final series = _completeSeries();
    final maxValue = series.fold<int>(
      0,
      (value, day) => math.max(value, day.total),
    );
    final interval = _niceInterval(maxValue);
    var maxY = math.max(interval, (maxValue / interval).ceil() * interval);
    if (maxY <= maxValue) maxY += interval;
    final barColor = context.isHrmsClay
        ? context.hrmsClay.semanticInk(
            AppColors.primary,
            background: context.hrmsClay.porcelain,
            minimumContrast: 3,
          )
        : AppColors.primary;

    return LayoutBuilder(
      builder: (context, constraints) {
        final slotWidth = series.length > 90 ? 14.0 : 18.0;
        final plotWidth = math.max(
          constraints.maxWidth,
          44 + series.length * slotWidth,
        );
        final labelEvery = math.max(1, (64 / slotWidth).ceil());
        final barWidth = series.length > 90 ? 6.0 : 8.0;
        final chart = SizedBox(
          width: plotWidth,
          height: constraints.maxHeight,
          child: BarChart(
            BarChartData(
              minY: 0,
              maxY: maxY,
              alignment: BarChartAlignment.spaceAround,
              borderData: FlBorderData(
                show: true,
                border: Border(bottom: BorderSide(color: colors.softBorder)),
              ),
              gridData: FlGridData(
                show: true,
                drawVerticalLine: false,
                horizontalInterval: interval,
                getDrawingHorizontalLine: (_) => FlLine(
                  color: colors.softBorder.withValues(alpha: 0.75),
                  strokeWidth: 1,
                  dashArray: const [4, 4],
                ),
              ),
              titlesData: FlTitlesData(
                topTitles: const AxisTitles(
                  sideTitles: SideTitles(showTitles: false),
                ),
                rightTitles: const AxisTitles(
                  sideTitles: SideTitles(showTitles: false),
                ),
                leftTitles: AxisTitles(
                  sideTitles: SideTitles(
                    showTitles: true,
                    reservedSize: 34,
                    interval: interval,
                    getTitlesWidget: (value, meta) {
                      if ((value - maxY).abs() < 0.001) {
                        return const SizedBox.shrink();
                      }
                      return SideTitleWidget(
                        meta: meta,
                        space: 6,
                        child: Text(
                          _compactCount(value.round()),
                          style: TextStyle(
                            color: colors.textTertiary,
                            fontSize: 10,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      );
                    },
                  ),
                ),
                bottomTitles: AxisTitles(
                  sideTitles: SideTitles(
                    showTitles: true,
                    reservedSize: 30,
                    getTitlesWidget: (value, meta) {
                      final index = value.toInt();
                      if (value != index ||
                          index < 0 ||
                          index >= series.length) {
                        return const SizedBox.shrink();
                      }
                      final lastIndex = series.length - 1;
                      final show =
                          index == lastIndex ||
                          (index % labelEvery == 0 &&
                              lastIndex - index >= labelEvery);
                      if (!show) return const SizedBox.shrink();
                      final day = series[index].day;
                      return SideTitleWidget(
                        meta: meta,
                        space: 7,
                        fitInside: SideTitleFitInsideData.fromTitleMeta(
                          meta,
                          distanceFromEdge: 3,
                        ),
                        child: Text(
                          '${day.day} ${_kMonths[day.month - 1]}',
                          style: TextStyle(
                            color: colors.textTertiary,
                            fontSize: 9.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ),
              barTouchData: BarTouchData(
                enabled: true,
                touchTooltipData: BarTouchTooltipData(
                  tooltipBorderRadius: BorderRadius.circular(AppRadius.sm),
                  tooltipPadding: const EdgeInsets.symmetric(
                    horizontal: AppSpacing.sm,
                    vertical: AppSpacing.xs,
                  ),
                  tooltipMargin: AppSpacing.sm,
                  fitInsideHorizontally: true,
                  fitInsideVertically: true,
                  getTooltipColor: (_) => const Color(0xFF111827),
                  getTooltipItem: (group, groupIndex, rod, rodIndex) {
                    final day = series[group.x];
                    return BarTooltipItem(
                      '${day.day.day} ${_kMonths[day.day.month - 1]}\n${_grp(day.total)} calls',
                      const TextStyle(
                        color: Colors.white,
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                        height: 1.35,
                      ),
                    );
                  },
                ),
              ),
              barGroups: [
                for (var index = 0; index < series.length; index++)
                  BarChartGroupData(
                    x: index,
                    barRods: [
                      BarChartRodData(
                        toY: series[index].total.toDouble(),
                        width: barWidth,
                        color: barColor,
                        borderRadius: const BorderRadius.vertical(
                          top: Radius.circular(4),
                        ),
                      ),
                    ],
                  ),
              ],
            ),
            key: const ValueKey('call-report-calls-per-day-chart'),
            duration: const Duration(milliseconds: 250),
            curve: AppCurve.standard,
          ),
        );
        return Semantics(
          label:
              'Calls per day chart for ${series.length} days. '
              'Highest daily total is $maxValue calls.',
          child: SingleChildScrollView(
            key: const ValueKey('call-report-calls-per-day-scroll'),
            scrollDirection: Axis.horizontal,
            reverse: true,
            child: chart,
          ),
        );
      },
    );
  }

  List<DayCallSummary> _completeSeries() {
    // UTC date-only values keep the zero-fill count stable even if a viewer is
    // in a daylight-saving timezone; report boundaries themselves are IST days.
    final start = DateTime.utc(from.year, from.month, from.day);
    final end = DateTime.utc(to.year, to.month, to.day);
    final sorted = [...days]
      ..sort((left, right) => left.day.compareTo(right.day));
    if (end.isBefore(start)) return sorted;
    final byDate = <String, DayCallSummary>{
      for (final day in sorted) _ymd(day.day): day,
    };
    final count = end.difference(start).inDays + 1;
    return List.generate(count, (index) {
      final day = start.add(Duration(days: index));
      return byDate[_ymd(day)] ??
          DayCallSummary(
            day: day,
            total: 0,
            incoming: 0,
            outgoing: 0,
            missed: 0,
            blocked: 0,
          );
    });
  }

  double _niceInterval(int maxValue) {
    if (maxValue <= 4) return 1;
    final rough = maxValue / 4;
    final exponent = (math.log(rough) / math.ln10).floor();
    final magnitude = math.pow(10, exponent).toDouble();
    final normalized = rough / magnitude;
    final nice = normalized <= 1
        ? 1.0
        : normalized <= 2
        ? 2.0
        : normalized <= 5
        ? 5.0
        : 10.0;
    return nice * magnitude;
  }
}

// ===========================================================================
// All calls tab — the flat, newest-first log (the original page body)
// ===========================================================================

class _AllCallsTab extends StatefulWidget {
  const _AllCallsTab({
    super.key,
    required this.api,
    required this.from,
    required this.to,
    required this.dateFilter,
    required this.onFiltersChanged,
    required this.onExportScopeChanged,
    required this.onBranchChanged,
    this.branchId,
    this.audioFactory,
  });

  final CallLogApi api;
  final String from;
  final String to;
  final FilterSpec dateFilter;
  final ValueChanged<List<FilterSpec>> onFiltersChanged;
  final ValueChanged<_AllCallsExportScope> onExportScopeChanged;
  final ValueChanged<String?> onBranchChanged;
  final String? branchId;
  final CallAudioHandle Function()? audioFactory;

  @override
  State<_AllCallsTab> createState() => _AllCallsTabState();
}

class _AllCallsTabState extends State<_AllCallsTab>
    with WidgetsBindingObserver, AutoRefreshMixin {
  final List<CoachingQueueEntry> _entries = [];
  final TextEditingController _searchCtrl = TextEditingController();
  Timer? _debounce;
  // Live updates without a manual refresh (Issue 6) via AutoRefreshMixin: it silently re-runs
  // [onAutoRefresh] on a timer + on app-resume, so a call an agent's phone just synced shows up on
  // its own. The silent reload keeps the list painted and is skipped while a fetch is in flight.
  bool _refreshInFlight = false;

  @override
  String? get realtimeResource => 'calls'; // instant push when a phone syncs / a recording lands
  @override
  Future<void> onAutoRefresh() async {
    if (mounted && context.useDataTable) {
      _tableController.refresh();
    } else {
      await _load(silent: true);
    }
    unawaited(_loadFilterOptions());
  }

  String _query = '';
  CallType? _typeFilter; // null = all directions
  String? _durationBucket;
  String? _leadState;
  String? _recordingState;
  String? _branchId; // null = all branches
  String? _agentId; // null = all agents
  // Branch + agent options for the searchable filters, pulled once from the report summary
  // (all branches/agents in the window) so the dropdowns stay populated regardless of the filter.
  List<BranchCallSummary> _branches = const [];
  List<AgentCallSummary> _agents = const [];
  bool _loading = true;
  bool _loadingMore = false;
  bool _autoLoadScheduled = false;
  bool _loadMoreFailed = false;
  int _requestGeneration = 0;
  int _filterOptionsGeneration = 0;
  String? _error;
  bool _notMigrated = false;
  bool _hasMore = false;
  ({String before, String beforeId})? _cursor;
  bool? _lastDataTableMode;
  final PagedListController _tableController = PagedListController();

  // ── recording playback (one shared player → at most one recording plays at a time) ──────────
  CallAudioHandle? _player;
  StreamSubscription<CallPlayerState>? _stateSub;
  StreamSubscription<Duration>? _posSub;
  StreamSubscription<Duration?>? _durSub;
  String? _activeCallId; // the call whose recording is loaded
  String? _urlLoadingCallId; // a play-url fetch is in flight for this call
  String?
  _playerErrorCallId; // a play error on this call → show a retry affordance
  String _playerErrorText = 'Playback session expired.';
  bool _playerErrorRecoverable = true;
  CallPlayerState _playerState = CallPlayerState.idle;
  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;

  @override
  void initState() {
    super.initState();
    _branchId = widget.branchId;
    WidgetsBinding.instance.addPostFrameCallback((_) => _publishFilters());
    _loadFilterOptions();
    startAutoRefresh(); // poll + refresh-on-resume (AutoRefreshMixin)
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final tableMode = context.useDataTable;
    if (_lastDataTableMode == tableMode) return;
    _lastDataTableMode = tableMode;
    if (!tableMode) {
      _load();
    }
  }

  @override
  void dispose() {
    stopAutoRefresh();
    _debounce?.cancel();
    _searchCtrl.dispose();
    _tableController.dispose();
    _stateSub?.cancel();
    _posSub?.cancel();
    _durSub?.cancel();
    _player?.dispose();
    super.dispose();
  }

  /// Populate the branch + agent dropdowns from the report summary (all branches/agents over the
  /// window). Best-effort — a 503/old backend just leaves the dropdowns showing "All".
  Future<void> _loadFilterOptions() async {
    final generation = ++_filterOptionsGeneration;
    final from = widget.from;
    final to = widget.to;
    try {
      final s = await widget.api.fetchSummary(from: from, to: to);
      if (!mounted || generation != _filterOptionsGeneration) return;
      setState(() {
        _branches = s.byBranch.where((b) => b.branchId != null).toList();
        _agents = s.byAgent.where((a) => a.agentId.isNotEmpty).toList();
      });
      _publishFilters();
    } catch (_) {
      // Non-fatal: the filters simply stay at "All branches" / "All agents".
    }
  }

  void _selectBranch(String? id) {
    if (id == _branchId) return;
    widget.onBranchChanged(id);
  }

  void _selectAgent(String? id) {
    if (id == _agentId) return;
    setState(() => _agentId = id);
    _publishFilters();
    _reloadCompactIfNeeded();
  }

  void _onSearch(String v) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 350), () {
      if (!mounted || v.trim() == _query) return;
      setState(() => _query = v.trim());
      _publishFilters();
      _reloadCompactIfNeeded();
    });
  }

  void _selectType(CallType? t) {
    if (t == _typeFilter) return;
    setState(() => _typeFilter = t);
    _publishFilters();
    _reloadCompactIfNeeded();
  }

  void _selectDurationBucket(String? value) {
    if (value == _durationBucket) return;
    setState(() => _durationBucket = value);
    _publishFilters();
    _reloadCompactIfNeeded();
  }

  void _selectLeadState(String? value) {
    if (value == _leadState) return;
    setState(() => _leadState = value);
    _publishFilters();
    _reloadCompactIfNeeded();
  }

  void _selectRecordingState(String? value) {
    if (value == _recordingState) return;
    setState(() => _recordingState = value);
    _publishFilters();
    _reloadCompactIfNeeded();
  }

  void _reloadCompactIfNeeded() {
    if (!context.useDataTable) _load();
  }

  Future<void> _load({bool silent = false}) async {
    // A silent (poll / resume) refresh keeps the current list painted and never overlaps another
    // fetch — it just slips the newest page in when it lands. A user-driven load shows the loader.
    if (silent && (_refreshInFlight || _loading)) return;
    final generation = ++_requestGeneration;
    final from = widget.from;
    final to = widget.to;
    final branchId = _branchId;
    final agentId = _agentId;
    final query = _query;
    final callType = _typeFilter?.name;
    final durationBucket = _durationBucket;
    final leadState = _leadState;
    final recordingState = _recordingState;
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
      final page = await widget.api.fetchReport(
        from: from,
        to: to,
        branchId: branchId,
        agentId: agentId,
        q: query.isEmpty ? null : query,
        callType: callType,
        durationBucket: durationBucket,
        leadState: leadState,
        recordingState: recordingState,
      );
      if (!mounted || generation != _requestGeneration) return;
      setState(() {
        _entries
          ..clear()
          ..addAll(page.entries);
        _hasMore = page.hasMore;
        _cursor = page.nextCursor;
        _loading = false;
        _refreshInFlight = false;
        _loadMoreFailed = false;
      });
    } on DioException catch (e) {
      if (!mounted || generation != _requestGeneration) return;
      // A failed SILENT refresh must not blank the painted list — just drop the in-flight flag and
      // wait for the next tick. Only a user-driven load surfaces the error/empty state.
      if (silent) {
        setState(() => _refreshInFlight = false);
        return;
      }
      setState(() {
        _loading = false;
        final data = e.response?.data;
        if (e.response?.statusCode == 503 &&
            data is Map &&
            data['error'] == 'not_migrated') {
          _notMigrated = true;
        } else {
          _error = 'Could not load the call report. Please try again.';
        }
      });
    } catch (_) {
      if (!mounted || generation != _requestGeneration) return;
      if (silent) {
        setState(() => _refreshInFlight = false);
        return;
      }
      setState(() {
        _loading = false;
        _error = 'Could not load the call report. Please try again.';
      });
    }
  }

  Future<void> _loadMore({bool manual = false}) async {
    // The auto-load is scheduled via a post-frame callback; the tab can be disposed (filter change
    // re-keys it) between scheduling and firing, so guard before the synchronous setState below.
    if (!mounted) return;
    _autoLoadScheduled = false;
    if (_loadingMore || !_hasMore || _cursor == null) return;
    final generation = _requestGeneration;
    final requestedCursor = _cursor!;
    final branchId = _branchId;
    final agentId = _agentId;
    final query = _query;
    final callType = _typeFilter?.name;
    final durationBucket = _durationBucket;
    final leadState = _leadState;
    final recordingState = _recordingState;
    setState(() {
      _loadingMore = true;
      if (manual) _loadMoreFailed = false;
    });
    try {
      final page = await widget.api.fetchReport(
        from: widget.from,
        to: widget.to,
        branchId: branchId,
        agentId: agentId,
        q: query.isEmpty ? null : query,
        callType: callType,
        durationBucket: durationBucket,
        leadState: leadState,
        recordingState: recordingState,
        before: requestedCursor.before,
        beforeId: requestedCursor.beforeId,
      );
      if (!mounted ||
          generation != _requestGeneration ||
          requestedCursor != _cursor) {
        return;
      }
      setState(() {
        final existing = _entries.map((entry) => entry.id).toSet();
        _entries.addAll(page.entries.where((entry) => existing.add(entry.id)));
        _hasMore = page.hasMore;
        _cursor = page.nextCursor;
        _loadingMore = false;
        _loadMoreFailed = false;
      });
    } catch (_) {
      if (!mounted || generation != _requestGeneration) return;
      setState(() {
        _loadingMore = false;
        _loadMoreFailed = true;
      });
    }
  }

  // ── recording playback (mirrors the customer Calls tab) ──────────────────────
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

  Future<void> _onPlayTapped(String callId) async {
    final player = _ensurePlayer();
    // Active recording, mid-playback or paused → just toggle play/pause. A FINISHED recording is
    // deliberately EXCLUDED here: re-tapping it falls through to the reload path below, which
    // replays it from the start by reloading the source. (seek(0)+play() on an already-'ended'
    // <audio> element stays silent on web — re-tapping a completed clip would otherwise play
    // nothing.)
    if (_activeCallId == callId &&
        _playerErrorCallId == null &&
        _playerState != CallPlayerState.completed) {
      if (_playerState == CallPlayerState.playing) {
        await player.pause();
      } else {
        unawaited(_playGuarded(player, callId));
      }
      return;
    }
    // Switching to a new recording (or replaying a finished one): STOP the current one FIRST so two
    // recordings can't overlap AND the old source is fully cleared before the next loads — a plain
    // pause() leaves the previous clip loaded in the shared player and it can bleed into / resume on
    // the new tap (the next setUrl alone doesn't reliably evict it).
    await player.stop();
    if (!mounted) return;
    setState(() {
      _urlLoadingCallId = callId;
      _playerErrorCallId = null;
      _activeCallId = callId;
      _position = Duration.zero;
      _duration = Duration.zero;
    });
    try {
      final url = await widget.api.fetchRecordingUrl(callId);
      // A later tap may have switched the active call while the URL was in flight.
      if (!mounted || _activeCallId != callId) return;
      await player.setUrl(url);
      if (!mounted || _activeCallId != callId) return;
      setState(() => _urlLoadingCallId = null);
      unawaited(_playGuarded(player, callId));
    } catch (e) {
      if (!mounted || _activeCallId != callId) return;
      final (message, recoverable) = _playbackError(e);
      setState(() {
        _urlLoadingCallId = null;
        _playerErrorCallId = callId;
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
    // NOT the file. Surface the real code (so the cause is diagnosable) and keep Retry + Download,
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

  /// Download the recording (a plain signed link) — always works, and the reliable fallback when
  /// the browser can't decode the format. On web this triggers the browser's save dialog.
  Future<void> _download(String callId) async {
    try {
      final url = await widget.api.fetchRecordingUrl(callId, download: true);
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

  @override
  Widget build(BuildContext context) {
    final tableMode = context.useDataTable;
    final filters = _filterSpecs();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!tableMode)
          Padding(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.xl,
              AppSpacing.md,
              AppSpacing.xl,
              AppSpacing.sm,
            ),
            child: _filterToolbar(filters),
          ),
        Expanded(child: _content(filters)),
      ],
    );
  }

  Widget _filterToolbar(List<FilterSpec> filters) => FilterToolbar(
    searchController: _searchCtrl,
    searchHint: 'Search calls by number or name',
    onSearchChanged: _onSearch,
    filters: filters,
    externalCompactFilterTrigger: true,
  );

  /// Exact Agent / Branch / Type / Date / Duration / Lead / Recording parity for table headers and the
  /// single compact [FilterFab]. Empty option sources remain visible as "All".
  List<FilterSpec> _filterSpecs() => [
    FilterSpec(
      label: 'Agent',
      allLabel: 'All agents',
      icon: Icons.person_outline_rounded,
      value: _agentId,
      options: [
        for (final a in _agents)
          AppSearchableItem<String?>(a.agentId, a.agentName),
      ],
      onChanged: _selectAgent,
    ),
    FilterSpec(
      label: 'Branch',
      allLabel: 'All branches',
      icon: Icons.apartment_rounded,
      value: _branchId,
      options: [
        for (final b in _branches)
          AppSearchableItem<String?>(b.branchId, b.branchName),
      ],
      onChanged: _selectBranch,
    ),
    FilterSpec(
      label: 'Type',
      allLabel: 'All calls',
      icon: Icons.filter_list_rounded,
      value: _typeFilter?.name,
      options: const [
        AppSearchableItem<String?>('incoming', 'Incoming'),
        AppSearchableItem<String?>('outgoing', 'Outgoing'),
        AppSearchableItem<String?>('missed', 'Missed'),
        AppSearchableItem<String?>('rejected', 'Rejected'),
        AppSearchableItem<String?>('blocked', 'Blocked'),
        AppSearchableItem<String?>('voicemail', 'Voicemail'),
        AppSearchableItem<String?>('unknown', 'Unknown'),
      ],
      onChanged: (s) =>
          _selectType(s == null ? null : CallType.values.byName(s)),
    ),
    widget.dateFilter,
    FilterSpec(
      label: 'Duration',
      allLabel: 'All durations',
      icon: Icons.timer_outlined,
      value: _durationBucket,
      options: const [
        AppSearchableItem<String?>('under_1m', 'Under 1 minute'),
        AppSearchableItem<String?>('one_to_five_min', '1 to under 5 minutes'),
        AppSearchableItem<String?>('five_plus_min', '5 minutes or more'),
      ],
      onChanged: _selectDurationBucket,
    ),
    FilterSpec(
      label: 'Lead',
      allLabel: 'All lead states',
      icon: Icons.person_search_outlined,
      value: _leadState,
      options: const [
        AppSearchableItem<String?>('linked', 'Lead'),
        AppSearchableItem<String?>('not_linked', 'Not a lead'),
      ],
      onChanged: _selectLeadState,
    ),
    FilterSpec(
      label: 'Recording',
      allLabel: 'All recordings',
      icon: Icons.mic_none_rounded,
      value: _recordingState,
      options: const [
        AppSearchableItem<String?>('ready', 'Ready'),
        AppSearchableItem<String?>('none', 'None'),
      ],
      onChanged: _selectRecordingState,
    ),
  ];

  void _publishFilters() {
    if (!mounted) return;
    widget.onFiltersChanged(_filterSpecs());
    widget.onExportScopeChanged((
      agentId: _agentId,
      query: _query.isEmpty ? null : _query,
      callType: _typeFilter?.name,
      durationBucket: _durationBucket,
      leadState: _leadState,
      recordingState: _recordingState,
    ));
  }

  Widget _content(List<FilterSpec> filters) {
    if (context.useDataTable) return _desktopTable(filters);
    if (_loading) return const BrandLoadingView();
    if (_error != null) {
      return EmptyState(
        icon: Icons.error_outline_rounded,
        title: 'Couldn’t load the report',
        message: _error!,
        actionLabel: 'Retry',
        onAction: _load,
      );
    }
    if (_notMigrated) {
      return const EmptyState(
        icon: Icons.cloud_sync_outlined,
        title: 'Call sync isn’t set up yet',
        message: 'This lights up once your agents start syncing their calls.',
      );
    }
    if (_entries.isEmpty) {
      final filtered =
          _query.isNotEmpty ||
          _typeFilter != null ||
          _durationBucket != null ||
          _leadState != null ||
          _recordingState != null ||
          _agentId != null ||
          _branchId != null;
      return EmptyState(
        title: filtered ? 'No matching calls' : 'No calls in this period',
        message: filtered
            ? 'Try a different search or call type.'
            : 'Try a wider date range or a different branch.',
      );
    }
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView.separated(
        padding: const EdgeInsets.fromLTRB(
          AppSpacing.xl,
          AppSpacing.sm,
          AppSpacing.xl,
          AppSpacing.xl,
        ),
        itemCount: _entries.length + (_hasMore ? 1 : 0),
        separatorBuilder: (_, _) => const SizedBox(height: AppSpacing.md),
        itemBuilder: (context, i) {
          if (i >= _entries.length) return _loadMoreTile();
          return _entryCard(_entries[i]);
        },
      ),
    );
  }

  Widget _desktopTable(List<FilterSpec> filters) {
    final filtersByLabel = {for (final filter in filters) filter.label: filter};
    final filtered =
        _query.isNotEmpty ||
        _typeFilter != null ||
        _durationBucket != null ||
        _leadState != null ||
        _recordingState != null ||
        _agentId != null ||
        _branchId != null;
    return AppPagedDataTable<CoachingQueueEntry>(
      controller: _tableController,
      refreshKey: _tableRefreshKey,
      pageSize: 50,
      fetch: _fetchTablePage,
      minTableWidth: 1820,
      loadErrorMessage: 'Could not load the call report. Please try again.',
      errorBuilder: _tableErrorBuilder,
      emptyBuilder: (_) => EmptyState(
        embedded: true,
        title: filtered ? 'No matching calls' : 'No calls in this period',
        message: filtered
            ? 'Try a different search or filter.'
            : 'Try a wider date range or a different branch.',
      ),
      columnFilters: {
        2: filtersByLabel['Agent']!,
        3: filtersByLabel['Branch']!,
        6: filtersByLabel['Type']!,
        7: filtersByLabel['Date']!,
        10: filtersByLabel['Duration']!,
        11: filtersByLabel['Lead']!,
        12: filtersByLabel['Recording']!,
      },
      controlBand: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _filterToolbar(filters),
          if (_activeCallId != null) ...[
            const SizedBox(height: AppSpacing.sm),
            _inlinePlayer(_activeCallId!),
          ],
        ],
      ),
      columns: const [
        DataColumn(label: Text('EMP CODE')),
        DataColumn(label: Text('ACTION')),
        DataColumn(label: Text('AGENT')),
        DataColumn(label: Text('BRANCH')),
        DataColumn(label: Text('CONTACT')),
        DataColumn(label: Text('PHONE')),
        DataColumn(label: Text('TYPE')),
        DataColumn(label: Text('DATE')),
        DataColumn(label: Text('CALL START TIME')),
        DataColumn(
          label: Text('CALL END TIME'),
          tooltip: 'Calculated from call start time and synced duration',
        ),
        DataColumn(label: Text('DURATION')),
        DataColumn(label: Text('LEAD')),
        DataColumn(label: Text('RECORDING')),
      ],
      cellsBuilder: (context, entry, _) {
        final hasRecording =
            _isRecordableCallType(entry.callType) &&
            entry.recordingStatus == 'active';
        final contact = entry.customerName ?? entry.cachedName;
        // The DATE column stays on occurred_at (the report's IST day bucket);
        // the start time prefers the device hangup clock when the server has it.
        final reportDay = callReportIstMoment(entry.occurredAt);
        final startSource = entry.startedAt ?? entry.occurredAt;
        final startedAt = callReportIstMoment(startSource);
        final calculatedEndAt = callReportCalculatedEndAt(
          entry.occurredAt,
          entry.durationSeconds,
          endedAt: entry.endedAt,
        );
        return [
          DataCell(_tableText(entry.agentEmpCode)),
          DataCell(
            hasRecording
                ? Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _playButton(entry.id),
                      _downloadButton(entry.id),
                    ],
                  )
                : const Text('—'),
          ),
          DataCell(_tableText(entry.agentName)),
          DataCell(_tableText(entry.agentBranchName)),
          DataCell(_tableText(contact)),
          DataCell(_tableText(entry.phone)),
          DataCell(_directionChip(entry.callType)),
          DataCell(Text(formatDate(reportDay), maxLines: 1)),
          DataCell(Text(formatTime(startedAt), maxLines: 1)),
          DataCell(
            Text(
              calculatedEndAt == null
                  ? '—'
                  : formatTime(callReportIstMoment(calculatedEndAt)),
              maxLines: 1,
            ),
          ),
          DataCell(Text(formatDurationHms(entry.durationSeconds))),
          DataCell(
            AppChip(
              label: entry.customerId == null ? 'Not a lead' : 'Lead',
              variant: entry.customerId == null
                  ? AppChipVariant.neutral
                  : AppChipVariant.success,
              dense: true,
            ),
          ),
          DataCell(
            AppChip(
              label: hasRecording ? 'Ready' : 'None',
              icon: hasRecording
                  ? Icons.mic_none_rounded
                  : Icons.mic_off_outlined,
              variant: hasRecording
                  ? AppChipVariant.info
                  : AppChipVariant.neutral,
              dense: true,
            ),
          ),
        ];
      },
    );
  }

  String get _tableRefreshKey => [
    widget.from,
    widget.to,
    _branchId ?? '',
    _agentId ?? '',
    _typeFilter?.name ?? '',
    _durationBucket ?? '',
    _leadState ?? '',
    _recordingState ?? '',
    _query,
  ].join('|');

  Future<PagedResult<CoachingQueueEntry>> _fetchTablePage(int page, int limit) {
    return widget.api.fetchReportPage(
      page: page,
      limit: limit,
      from: widget.from,
      to: widget.to,
      branchId: _branchId,
      agentId: _agentId,
      q: _query.isEmpty ? null : _query,
      callType: _typeFilter?.name,
      durationBucket: _durationBucket,
      leadState: _leadState,
      recordingState: _recordingState,
    );
  }

  Widget _tableErrorBuilder(
    BuildContext context,
    Object error,
    VoidCallback retry,
  ) {
    if (error is DioException &&
        error.response?.statusCode == 503 &&
        error.response?.data is Map &&
        (error.response?.data as Map)['error'] == 'not_migrated') {
      return const EmptyState(
        embedded: true,
        icon: Icons.cloud_sync_outlined,
        title: 'Call sync isn’t set up yet',
        message: 'This lights up once your agents start syncing their calls.',
      );
    }
    return EmptyState(
      embedded: true,
      icon: Icons.error_outline_rounded,
      title: 'Couldn’t load the report',
      message: 'Could not load the call report. Please try again.',
      actionLabel: 'Retry',
      onAction: retry,
    );
  }

  Widget _tableText(String? value) {
    final text = value?.trim();
    return Text(
      text == null || text.isEmpty ? '—' : text,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    );
  }

  Widget _directionChip(CallType type) {
    final (label, icon, variant) = switch (type) {
      CallType.incoming => (
        'Incoming',
        Icons.call_received_rounded,
        AppChipVariant.info,
      ),
      CallType.outgoing => (
        'Outgoing',
        Icons.call_made_rounded,
        AppChipVariant.success,
      ),
      CallType.missed => (
        'Missed',
        Icons.call_missed_rounded,
        AppChipVariant.danger,
      ),
      CallType.rejected => (
        'Rejected',
        Icons.phone_disabled_rounded,
        AppChipVariant.warning,
      ),
      CallType.blocked => (
        'Blocked',
        Icons.block_rounded,
        AppChipVariant.neutral,
      ),
      CallType.voicemail => (
        'Voicemail',
        Icons.voicemail_rounded,
        AppChipVariant.info,
      ),
      CallType.unknown => (
        'Unknown',
        Icons.help_outline_rounded,
        AppChipVariant.neutral,
      ),
    };
    return AppChip(label: label, icon: icon, variant: variant, dense: true);
  }

  Widget _loadMoreTile() {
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
            : TextButton(
                onPressed: () => _loadMore(manual: true),
                child: Text(_loadMoreFailed ? 'Retry load more' : 'Load more'),
              ),
      ),
    );
  }

  Widget _entryCard(CoachingQueueEntry e) {
    final colors = context.colors;
    // Prefer a human name (saved CRM customer, else the agent's device contact name); fall back to
    // the raw number, and only to "Unknown number" when no number was captured at all.
    final name = e.customerName ?? e.cachedName;
    final number = e.phone;
    final title = name ?? number ?? 'Unknown number';
    final showNumber = name != null && number != null;
    final hasRecording =
        _isRecordableCallType(e.callType) && e.recordingStatus == 'active';
    final isLead = e.customerId != null;
    final (dirIcon, dirColor, dirLabel) = _dir(e.callType);
    final durTxt = formatDurationHms(e.durationSeconds);
    final reportDay = callReportIstMoment(e.occurredAt);
    final startedAt = callReportIstMoment(e.startedAt ?? e.occurredAt);
    final calculatedEndAt = callReportCalculatedEndAt(
      e.occurredAt,
      e.durationSeconds,
      endedAt: e.endedAt,
    );
    // Owner report 26-Aug-2026 (client screenshot, All calls on a phone): every fact in the card
    // — Date, Call start, Call end, Duration — was painted in the call-DIRECTION colour, so a
    // whole card read green for an outgoing call and red for a missed one. Those are neutral
    // facts, not status: a red "Duration: 00:02:13" reads like an error, and the block of bold
    // coloured text is hard to scan. Only the direction label carries the status colour now;
    // the facts use the shared secondary text token, matching every other compact card.
    final directionStyle = TextStyle(
      color: dirColor,
      fontSize: 11.5,
      fontWeight: FontWeight.w700,
    );
    final metadataStyle = TextStyle(
      color: colors.textSecondary,
      fontSize: 11.5,
      fontWeight: FontWeight.w600,
    );
    final isActive = _activeCallId == e.id;
    final empCode = e.agentEmpCode?.trim() ?? '';
    final branch = e.agentBranchName?.trim() ?? '';
    return HrmsClaySurface(
      key: ValueKey('call-report-card-${e.id}'),
      padding: const EdgeInsets.all(AppSpacing.lg),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // IntrinsicHeight bounds the row's height so the recording controls can centre
          // vertically against the (taller) name/agent/time block — without it a start-aligned
          // Row pins the play/download icons to the top of the card.
          IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  width: 38,
                  height: 38,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: dirColor.withValues(
                      alpha: colors.isDark ? 0.24 : 0.14,
                    ),
                    borderRadius: BorderRadius.circular(AppRadius.md),
                  ),
                  child: Icon(dirIcon, size: 19, color: dirColor),
                ),
                const SizedBox(width: AppSpacing.md),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Flexible(
                            child: Text(
                              title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: colors.textPrimary,
                                fontWeight: FontWeight.w800,
                                fontSize: 15,
                              ),
                            ),
                          ),
                          const SizedBox(width: AppSpacing.sm),
                          // Lead-or-not flag — green "Lead" when this number is linked to a customer.
                          _chip(
                            isLead ? 'Lead' : 'Not a lead',
                            isLead ? AppColors.success : colors.textTertiary,
                            colors,
                          ),
                        ],
                      ),
                      if (showNumber) ...[
                        const SizedBox(height: 2),
                        Text(
                          number,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: colors.textSecondary,
                            fontSize: 12.5,
                          ),
                        ),
                      ],
                      const SizedBox(height: 6),
                      Row(
                        children: [
                          if (empCode.isNotEmpty) ...[
                            EmployeeCodeChip(empCode, dense: true),
                            const SizedBox(width: AppSpacing.sm),
                          ],
                          Expanded(
                            child: Text(
                              branch.isEmpty
                                  ? e.agentName
                                  : '${e.agentName} · $branch',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: colors.textTertiary,
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 2),
                      Wrap(
                        spacing: AppSpacing.md,
                        runSpacing: 2,
                        children: [
                          Text(dirLabel, style: directionStyle),
                          Text(
                            'Date: ${formatDate(reportDay)}',
                            style: metadataStyle,
                          ),
                          Text(
                            'Call start: ${formatTime(startedAt)}',
                            style: metadataStyle,
                          ),
                          Text(
                            'Call end: ${calculatedEndAt == null ? '—' : formatTime(callReportIstMoment(calculatedEndAt))}',
                            style: metadataStyle,
                          ),
                          Text('Duration: $durTxt', style: metadataStyle),
                        ],
                      ),
                    ],
                  ),
                ),
                // Recording play + download — only when an ACTIVE recording exists for this call.
                // Centred vertically (widthFactor:1 keeps it hugging the buttons horizontally) so the
                // icons sit mid-card beside the name block, not pinned above it.
                if (hasRecording) ...[
                  const SizedBox(width: AppSpacing.sm),
                  Center(
                    widthFactor: 1,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [_playButton(e.id), _downloadButton(e.id)],
                    ),
                  ),
                ],
              ],
            ),
          ),
          // Inline player for the currently-playing call (slider + clock, or an error + retry).
          if (isActive) ...[
            const SizedBox(height: AppSpacing.md),
            _inlinePlayer(e.id),
          ],
        ],
      ),
    );
  }

  Widget _downloadButton(String callId) {
    return IconButton(
      tooltip: 'Download recording',
      visualDensity: VisualDensity.compact,
      onPressed: () => _download(callId),
      icon: Icon(
        Icons.download_rounded,
        color: context.colors.textSecondary,
        size: 20,
      ),
    );
  }

  Widget _playButton(String callId) {
    final loading = _urlLoadingCallId == callId;
    if (loading) {
      return const SizedBox(
        width: 40,
        height: 40,
        child: Padding(
          padding: EdgeInsets.all(10),
          child: CircularProgressIndicator(strokeWidth: 2),
        ),
      );
    }
    final hasError = _playerErrorCallId == callId;
    final playing =
        _activeCallId == callId && _playerState == CallPlayerState.playing;
    final icon = hasError
        ? Icons.refresh_rounded
        : (playing ? Icons.pause_rounded : Icons.play_arrow_rounded);
    return Material(
      color: AppColors.primary.withValues(alpha: 0.12),
      shape: const CircleBorder(),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => _onPlayTapped(callId),
        child: SizedBox(
          width: 40,
          height: 40,
          child: Icon(icon, color: AppColors.primary, size: 22),
        ),
      ),
    );
  }

  Widget _inlinePlayer(String callId) {
    final colors = context.colors;
    if (_playerErrorCallId == callId) {
      return Row(
        children: [
          const Icon(
            Icons.error_outline_rounded,
            size: 16,
            color: AppColors.error,
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              _playerErrorText,
              style: TextStyle(color: colors.textSecondary, fontSize: 12),
            ),
          ),
          if (_playerErrorRecoverable)
            TextButton(
              onPressed: () => _onPlayTapped(callId),
              child: const Text('Retry'),
            ),
          TextButton(
            onPressed: () => _download(callId),
            child: const Text('Download'),
          ),
        ],
      );
    }
    final dur = _duration.inMilliseconds > 0 ? _duration : Duration.zero;
    final pos = _position > dur ? dur : _position;
    final maxMs = dur.inMilliseconds.toDouble();
    return Row(
      children: [
        Text(
          _fmtClock(pos),
          style: TextStyle(color: colors.textTertiary, fontSize: 11),
        ),
        Expanded(
          child: SliderTheme(
            data: SliderTheme.of(context).copyWith(
              trackHeight: 3,
              thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
              overlayShape: const RoundSliderOverlayShape(overlayRadius: 14),
              activeTrackColor: AppColors.primary,
            ),
            child: Slider(
              value: maxMs > 0
                  ? pos.inMilliseconds.clamp(0, dur.inMilliseconds).toDouble()
                  : 0,
              max: maxMs > 0 ? maxMs : 1,
              onChanged: maxMs > 0
                  ? (v) => _player?.seek(Duration(milliseconds: v.round()))
                  : null,
            ),
          ),
        ),
        Text(
          _fmtClock(dur),
          style: TextStyle(color: colors.textTertiary, fontSize: 11),
        ),
      ],
    );
  }

  String _fmtClock(Duration d) {
    final m = d.inMinutes;
    final s = d.inSeconds % 60;
    return '$m:${s.toString().padLeft(2, '0')}';
  }

  Widget _chip(String label, Color color, AppPalette colors) => Container(
    padding: const EdgeInsets.symmetric(horizontal: AppSpacing.sm, vertical: 3),
    decoration: BoxDecoration(
      color: color.withValues(alpha: 0.12),
      borderRadius: BorderRadius.circular(AppRadius.sm),
    ),
    child: Text(
      label,
      style: TextStyle(color: color, fontSize: 11, fontWeight: FontWeight.w700),
    ),
  );

  (IconData, Color, String) _dir(CallType t) => switch (t) {
    CallType.incoming => (
      Icons.call_received_rounded,
      AppColors.accentBlue,
      'Incoming',
    ),
    CallType.outgoing => (
      Icons.call_made_rounded,
      AppColors.success,
      'Outgoing',
    ),
    CallType.missed => (Icons.call_missed_rounded, AppColors.error, 'Missed'),
    CallType.rejected => (
      Icons.phone_disabled_rounded,
      AppColors.warning,
      'Rejected',
    ),
    CallType.blocked => (Icons.block_rounded, AppColors.secondary, 'Blocked'),
    CallType.voicemail => (
      Icons.voicemail_rounded,
      AppColors.accentViolet,
      'Voicemail',
    ),
    CallType.unknown => (
      Icons.help_outline_rounded,
      AppColors.tertiary,
      'Unknown',
    ),
  };
}
