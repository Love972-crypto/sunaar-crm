import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/responsive.dart';
import '../../core/theme.dart';
import '../../services/sync_health_api.dart';
import '../../state/app_state.dart';
import '../../widgets/app_button.dart';
import '../../widgets/app_chip.dart';
import '../../widgets/app_copy_field.dart';
import '../../widgets/app_paged_data_table.dart';
import '../../widgets/app_searchable_select.dart';
import '../../widgets/brand_loading_view.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/employee_label.dart';
import '../../widgets/filter_bar.dart';
import '../../widgets/filter_toolbar.dart';
import '../../widgets/in_memory_windowed_list.dart';
import '../../widgets/paged_list_view.dart';
import 'app_shell.dart';

/// Day 93 (T3) — admin "Call sync activity" view. Lists CRM agents and HOW RECENTLY each one's
/// device last reached the backend (server-stamped). Sync is foreground-only, so the honest
/// signal is "last opened + synced", NOT "broken": an agent on leave / a day off looks the same
/// as one whose sync is genuinely stuck. The copy is therefore timestamp-first and neutral, with
/// a copyable nudge for the agents an admin may want to follow up with.
/// The page header's own box, so a test can read the band gutter it was given
/// rather than its position on screen (`D-400`).
const Key syncHealthHeaderKey = ValueKey<String>('sync-health-header');

class SyncHealthPage extends StatefulWidget {
  const SyncHealthPage({super.key, this.api});

  final SyncHealthApi? api;

  @override
  State<SyncHealthPage> createState() => _SyncHealthPageState();
}

class _SyncHealthPageState extends State<SyncHealthPage>
    with SingleTickerProviderStateMixin {
  SyncHealthApi get _api => widget.api ?? context.read<SyncHealthApi>();

  final _search = TextEditingController();
  final _compactController = InMemoryWindowController();
  late final TabController _tab;
  int _activeTab = 0;

  bool _loading = true;
  String? _error;
  bool _notMigrated = false;
  bool _noBranch = false;
  SyncHealthResult? _result;
  int _syncRevision = 0;
  String _query = '';
  String? _branchFilter; // selected branch_id; null = all branches
  String? _empCodeFilter;
  String? _agentFilter;
  String? _lastSyncedFilter;
  String? _appVersionFilter;
  String? _platformFilter;
  String? _statusFilter;

  // Day 95 (T2) — recording match rate tab (lazy-loaded on first view).
  bool _recRequested = false;
  bool _recLoading = false;
  bool _recNotMigrated = false;
  bool _recNoBranch = false;
  String? _recError;
  RecordingStatsResult? _rec;

  // Day 95 (T3) — storage tab (lazy-loaded on first view).
  bool _stoRequested = false;
  bool _stoLoading = false;
  bool _stoNotMigrated = false;
  String? _stoError;
  StorageSummary? _sto;

  // Unified native reliability: call metadata, recordings, movement capture
  // and movement upload are intentionally four independent pipelines.
  bool _pipelineRequested = false;
  bool _pipelineLoading = false;
  bool _pipelineNotMigrated = false;
  String? _pipelineError;
  MobilePipelineHealthResult? _pipelines;

  @override
  void initState() {
    super.initState();
    _tab = TabController(length: 4, vsync: this);
    // Lazy-load the other tabs the first time each is opened — one fetch per tab, not three on
    // open (keeps within the per-user read limiter).
    _tab.addListener(() {
      if (_activeTab != _tab.index && mounted) {
        setState(() => _activeTab = _tab.index);
      }
      if (_tab.index == 1 && !_recRequested) {
        _recRequested = true;
        _loadRecording();
      } else if (_tab.index == 2 && !_stoRequested) {
        _stoRequested = true;
        _loadStorage();
      } else if (_tab.index == 3 && !_pipelineRequested) {
        _pipelineRequested = true;
        _loadPipelines();
      }
    });
    _load();
  }

  @override
  void dispose() {
    _search.dispose();
    _compactController.dispose();
    _tab.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    _compactController.reset();
    setState(() {
      _loading = true;
      _error = null;
      _notMigrated = false;
      _noBranch = false;
    });
    try {
      final res = await _api.fetch();
      if (!mounted) return;
      setState(() {
        _result = res;
        _syncRevision += 1;
        _loading = false;
      });
    } on DioException catch (e) {
      if (!mounted) return;
      final code = e.response?.statusCode;
      final body = e.response?.data;
      final err = body is Map ? body['error'] : null;
      setState(() {
        _loading = false;
        if (code == 503 && err == 'not_migrated') {
          _notMigrated = true;
        } else if (code == 400 && err == 'no_branch_assigned') {
          _noBranch = true;
        } else if (code == 403) {
          _error = 'You don’t have access to the sync activity view.';
        } else {
          _error =
              'Could not load sync activity. Check your connection and try again.';
        }
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error =
            'Could not load sync activity. Check your connection and try again.';
      });
    }
  }

  // ── T2: recording match rate ──────────────────────────────────────────────
  Future<void> _loadRecording() async {
    setState(() {
      _recLoading = true;
      _recError = null;
      _recNotMigrated = false;
      _recNoBranch = false;
    });
    try {
      // Tenant-wide for an admin (the per-branch breakdown is in the body); manager is
      // server-force-scoped. No coupling to the Sync tab's branch filter — avoids a stale fetch.
      final res = await _api.fetchRecordingStats();
      if (!mounted) return;
      setState(() {
        _rec = res;
        _recLoading = false;
      });
    } on DioException catch (e) {
      if (!mounted) return;
      final code = e.response?.statusCode;
      final body = e.response?.data;
      final err = body is Map ? body['error'] : null;
      setState(() {
        _recLoading = false;
        if (code == 503 && err == 'not_migrated') {
          _recNotMigrated = true;
        } else if (code == 400 && err == 'no_branch_assigned') {
          _recNoBranch = true;
        } else if (code == 403) {
          _recError = 'You don’t have access to recording stats.';
        } else {
          _recError =
              'Could not load recording stats. Check your connection and try again.';
        }
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _recLoading = false;
        _recError =
            'Could not load recording stats. Check your connection and try again.';
      });
    }
  }

  // ── T3: storage usage (tenant self-view) ──────────────────────────────────
  Future<void> _loadStorage() async {
    setState(() {
      _stoLoading = true;
      _stoError = null;
      _stoNotMigrated = false;
    });
    try {
      final res = await _api.fetchStorageSummary();
      if (!mounted) return;
      setState(() {
        _sto = res;
        _stoLoading = false;
      });
    } on DioException catch (e) {
      if (!mounted) return;
      final code = e.response?.statusCode;
      final body = e.response?.data;
      final err = body is Map ? body['error'] : null;
      setState(() {
        _stoLoading = false;
        if (code == 503 && err == 'not_migrated') {
          _stoNotMigrated = true;
        } else if (code == 403) {
          _stoError = 'You don’t have access to storage usage.';
        } else {
          _stoError =
              'Could not load storage usage. Check your connection and try again.';
        }
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _stoLoading = false;
        _stoError =
            'Could not load storage usage. Check your connection and try again.';
      });
    }
  }

  Future<void> _loadPipelines() async {
    setState(() {
      _pipelineLoading = true;
      _pipelineError = null;
      _pipelineNotMigrated = false;
    });
    try {
      final result = await _api.fetchMobilePipelineHealth();
      if (!mounted) return;
      setState(() {
        _pipelines = result;
        _pipelineLoading = false;
      });
    } on DioException catch (error) {
      if (!mounted) return;
      final body = error.response?.data;
      final code = body is Map ? body['error'] : null;
      setState(() {
        _pipelineLoading = false;
        if (error.response?.statusCode == 503 && code == 'not_migrated') {
          _pipelineNotMigrated = true;
        } else if (error.response?.statusCode == 403) {
          _pipelineError = 'You don’t have access to device pipeline health.';
        } else {
          _pipelineError =
              'Could not load device pipeline health. Check your connection and try again.';
        }
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _pipelineLoading = false;
        _pipelineError =
            'Could not load device pipeline health. Check your connection and try again.';
      });
    }
  }

  void _refreshActive() {
    switch (_tab.index) {
      case 1:
        _recRequested = true;
        _loadRecording();
        break;
      case 2:
        _stoRequested = true;
        _loadStorage();
        break;
      case 3:
        _pipelineRequested = true;
        _loadPipelines();
        break;
      default:
        _load();
    }
  }

  bool get _isAdmin {
    final role = context.read<AppState>().currentUser?.role ?? '';
    return role == 'super_admin' || role == 'admin';
  }

  /// Distinct branches present in the loaded agents — the filter offers only branches that
  /// actually have CRM agents, so the auto-created default "Head Office" branch shows up here
  /// ONLY when real agents sit in it (never as empty noise).
  List<MapEntry<String, String>> get _branchOptions {
    final res = _result;
    if (res == null) return const [];
    final seen = <String, String>{};
    for (final a in res.agents) {
      final id = a.branchId;
      if (id != null && id.isNotEmpty) {
        seen[id] = a.branchName ?? 'Branch';
      }
    }
    final entries = seen.entries.toList()
      ..sort((a, b) => a.value.toLowerCase().compareTo(b.value.toLowerCase()));
    return entries;
  }

  List<SyncHealthAgent> get _filtered {
    final res = _result;
    if (res == null) return const [];
    final q = _query.trim().toLowerCase();
    return res.agents.where((a) {
      if (_empCodeFilter != null && a.empCode != _empCodeFilter) return false;
      if (_agentFilter != null && a.userId != _agentFilter) return false;
      if (_branchFilter != null && a.branchId != _branchFilter) return false;
      if (_appVersionFilter != null && a.appVersion != _appVersionFilter) {
        return false;
      }
      if (_platformFilter != null && a.platform != _platformFilter) {
        return false;
      }
      if (_statusFilter != null && a.syncState != _statusFilter) return false;
      if (!_matchesLastSynced(a, _lastSyncedFilter)) return false;
      if (q.isEmpty) return true;
      return a.name.toLowerCase().contains(q) ||
          (a.empCode ?? '').toLowerCase().contains(q) ||
          (a.mobile ?? '').toLowerCase().contains(q) ||
          (a.branchName ?? '').toLowerCase().contains(q) ||
          (a.appVersion ?? '').toLowerCase().contains(q) ||
          (a.platform ?? '').toLowerCase().contains(q);
    }).toList();
  }

  bool _matchesLastSynced(SyncHealthAgent agent, String? filter) {
    if (filter == null) return true;
    final lastSeen = agent.lastSeenAt;
    if (filter == 'never') return lastSeen == null;
    if (lastSeen == null) return false;
    final age = DateTime.now().difference(lastSeen.toLocal());
    return switch (filter) {
      'last_24h' => age <= const Duration(hours: 24),
      'last_7d' =>
        age > const Duration(hours: 24) && age <= const Duration(days: 7),
      'last_30d' =>
        age > const Duration(days: 7) && age <= const Duration(days: 30),
      'older' => age > const Duration(days: 30),
      _ => true,
    };
  }

  List<AppSearchableItem<String?>> _distinctOptions(
    String? Function(SyncHealthAgent agent) valueOf, {
    String Function(String value)? labelOf,
  }) {
    final values = <String>{};
    for (final agent in _result?.agents ?? const <SyncHealthAgent>[]) {
      final value = valueOf(agent)?.trim() ?? '';
      if (value.isNotEmpty) values.add(value);
    }
    final sorted = values.toList()
      ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    return [
      for (final value in sorted)
        AppSearchableItem<String?>(value, labelOf?.call(value) ?? value),
    ];
  }

  String get _filterRefreshKey => [
    _syncRevision,
    _query,
    _empCodeFilter ?? '',
    _agentFilter ?? '',
    _branchFilter ?? '',
    _lastSyncedFilter ?? '',
    _appVersionFilter ?? '',
    _platformFilter ?? '',
    _statusFilter ?? '',
  ].join('|');

  String _reminderText(SyncHealthAgent agent) =>
      'Hi ${agent.name}, please open the Anvatrix app and tap "Sync calls" so your recent '
      'calls stay up to date. If it asks for permission or battery settings, please allow them. Thanks!';

  void _copyReminder(SyncHealthAgent agent) {
    copyAppValue(
      context,
      label: 'reminder',
      value: _reminderText(agent),
      copiedMessage:
          'Reminder copied — paste it into WhatsApp or SMS for ${agent.name}.',
    );
  }

  /// The Sync-tab branch filter as a [FilterSpec] for the mobile [FilterFab] — mirrors the
  /// inline branch dropdown built in [_controls] (same value, options and onChanged). Empty
  /// when the branch filter doesn't apply (non-admin, or fewer than two branches with agents),
  /// so the FAB only appears when there's actually something to filter.
  List<FilterSpec> _filterSpecs() {
    final codeOptions = _distinctOptions((agent) => agent.empCode);
    final versionOptions = _distinctOptions(
      (agent) => agent.appVersion,
      labelOf: (value) => 'v$value',
    );
    final platformOptions = _distinctOptions((agent) => agent.platform);
    return [
      if (codeOptions.isNotEmpty)
        FilterSpec(
          label: 'Emp code',
          allLabel: 'All employee codes',
          icon: Icons.badge_outlined,
          value: _empCodeFilter,
          options: codeOptions,
          onChanged: (value) => setState(() => _empCodeFilter = value),
        ),
      FilterSpec(
        label: 'Agent',
        allLabel: 'All agents',
        icon: Icons.person_outline_rounded,
        value: _agentFilter,
        options: [
          for (final agent in _result?.agents ?? const <SyncHealthAgent>[])
            AppSearchableItem<String?>(
              agent.userId,
              agent.name,
              searchText: '${agent.empCode ?? ''} ${agent.mobile ?? ''}',
            ),
        ],
        onChanged: (value) => setState(() => _agentFilter = value),
      ),
      if (_isAdmin && _branchOptions.length > 1)
        FilterSpec(
          label: 'Branch',
          allLabel: 'All branches',
          icon: Icons.apartment_outlined,
          value: _branchFilter,
          options: [
            for (final entry in _branchOptions)
              AppSearchableItem<String?>(entry.key, entry.value),
          ],
          onChanged: (value) => setState(() => _branchFilter = value),
        ),
      FilterSpec(
        label: 'Last synced',
        allLabel: 'Any sync age',
        icon: Icons.schedule_rounded,
        value: _lastSyncedFilter,
        options: const [
          AppSearchableItem<String?>('last_24h', 'Last 24 hours'),
          AppSearchableItem<String?>('last_7d', '1 to 7 days ago'),
          AppSearchableItem<String?>('last_30d', '8 to 30 days ago'),
          AppSearchableItem<String?>('older', 'More than 30 days ago'),
          AppSearchableItem<String?>('never', 'Never synced'),
        ],
        onChanged: (value) => setState(() => _lastSyncedFilter = value),
      ),
      if (versionOptions.isNotEmpty)
        FilterSpec(
          label: 'App version',
          allLabel: 'All app versions',
          icon: Icons.system_update_alt_rounded,
          value: _appVersionFilter,
          options: versionOptions,
          onChanged: (value) => setState(() => _appVersionFilter = value),
        ),
      if (platformOptions.isNotEmpty)
        FilterSpec(
          label: 'Platform',
          allLabel: 'All platforms',
          icon: Icons.devices_rounded,
          value: _platformFilter,
          options: platformOptions,
          onChanged: (value) => setState(() => _platformFilter = value),
        ),
      FilterSpec(
        label: 'Status',
        allLabel: 'All statuses',
        icon: Icons.sync_problem_rounded,
        value: _statusFilter,
        options: const [
          AppSearchableItem<String?>('ok', 'Active'),
          AppSearchableItem<String?>('stale', 'Quiet'),
          AppSearchableItem<String?>('never', 'Never synced'),
        ],
        onChanged: (value) => setState(() => _statusFilter = value),
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final filters = _filterSpecs();
    return AppShell(
      activeNav: 'sync-health',
      floatingActionButton:
          context.useCompactDataFilters &&
              _activeTab == 0 &&
              _result != null &&
              _error == null &&
              filters.isNotEmpty
          ? FilterFab(filters: filters, heroTag: 'sync-health-filter-fab')
          : null,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _header(),
          _tabBar(),
          Expanded(
            child: TabBarView(
              controller: _tab,
              children: [
                _body(filters), // Sync activity (T1)
                _recordingBody(), // Recording match rate (T2)
                _storageBody(), // Storage usage (T3)
                _pipelineBody(), // Unified native pipeline reliability
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _header() {
    final colors = context.colors;
    return Padding(
      key: syncHealthHeaderKey,
      // `75:597` pads 24/28, `80:480` 24/20, `600:21508` 16 (`D-400`).
      padding: context.callHeaderPadding,
      child: Row(
        children: [
          Expanded(
            child: Text(
              'Call sync health',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: context.pageTitleSize,
                fontWeight: FontWeight.w800,
                color: colors.textPrimary,
              ),
            ),
          ),
          const SizedBox(width: AppSpacing.md),
          AppButton(
            label: 'Refresh',
            icon: Icons.refresh_rounded,
            variant: AppButtonVariant.secondary,
            onPressed: _refreshActive,
          ),
        ],
      ),
    );
  }

  Widget _tabBar() {
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: context.callGutterX),
      child: TabBar(
        controller: _tab,
        isScrollable: true,
        tabAlignment: TabAlignment.start,
        labelColor: AppColors.primary,
        unselectedLabelColor: context.colors.textSecondary,
        indicatorColor: AppColors.primary,
        tabs: const [
          Tab(text: 'Sync'),
          Tab(text: 'Recordings'),
          Tab(text: 'Storage'),
          Tab(text: 'Device pipelines'),
        ],
      ),
    );
  }

  Widget _body(List<FilterSpec> filters) {
    if (_loading && _result == null) {
      return const BrandLoadingView(message: 'Loading sync activity…');
    }
    if (_notMigrated) {
      return Center(
        child: EmptyState(
          icon: Icons.cloud_off_rounded,
          title: 'Sync monitoring not set up yet',
          message:
              'The call-sync heartbeat table hasn’t been migrated on the server yet. Once the '
              'Day 93 migration runs, agent sync activity will appear here automatically.',
          actionLabel: 'Retry',
          onAction: _load,
        ),
      );
    }
    if (_noBranch) {
      return const Center(
        child: EmptyState(
          icon: Icons.info_outline_rounded,
          title: 'No branch assigned',
          message:
              'Your account has no branch yet. Ask an admin to assign one so you can see your '
              'branch’s agents here.',
        ),
      );
    }
    if (_error != null) return _errorState(_error!);

    final res = _result!;
    if (res.agents.isEmpty) {
      return const Center(
        child: EmptyState(
          title: 'No call-sync agents yet',
          message:
              'No active CRM users are set up to sync calls yet. Invite agents and enable CRM '
              'access, and their sync activity will show up here.',
        ),
      );
    }

    final filtered = _filtered;
    if (context.useDataTable) {
      final filtersByLabel = {
        for (final filter in filters) filter.label: filter,
      };

      Future<PagedResult<SyncHealthAgent>> fetch(int page, int limit) async {
        final start = (page - 1) * limit;
        if (start >= filtered.length) {
          return PagedResult<SyncHealthAgent>(const [], filtered.length);
        }
        final end = start + limit < filtered.length
            ? start + limit
            : filtered.length;
        return PagedResult<SyncHealthAgent>(
          filtered.sublist(start, end),
          filtered.length,
        );
      }

      return RefreshIndicator(
        onRefresh: _load,
        child: ListView(
          padding: EdgeInsets.zero,
          children: [
            Padding(
              padding: EdgeInsets.symmetric(horizontal: context.callGutterX),
              child: _summaryBanner(res),
            ),
            const SizedBox(height: AppSpacing.lg),
            AppPagedDataTable<SyncHealthAgent>(
              fetch: fetch,
              refreshKey: _filterRefreshKey,
              pageSize: 50,
              minTableWidth: 1120,
              naturalHeight: true,
              columnFilters: {
                0: ?filtersByLabel['Emp code'],
                1: ?filtersByLabel['Agent'],
                2: ?filtersByLabel['Branch'],
                4: ?filtersByLabel['Last synced'],
                5: ?filtersByLabel['App version'],
                6: ?filtersByLabel['Platform'],
                7: ?filtersByLabel['Status'],
              },
              controlBand: _controls(filters),
              emptyBuilder: (_) => const EmptyState(
                embedded: true,
                title: 'No matching agents',
                message: 'No agents match the current search or filters.',
              ),
              columns: const [
                DataColumn(label: Text('EMP CODE')),
                DataColumn(label: Text('AGENT')),
                DataColumn(label: Text('BRANCH')),
                DataColumn(label: Text('MOBILE')),
                DataColumn(label: Text('LAST SYNCED')),
                DataColumn(label: Text('APP VERSION')),
                DataColumn(label: Text('PLATFORM')),
                DataColumn(label: Text('STATUS')),
                DataColumn(label: Text('ACTION')),
              ],
              cellsBuilder: (context, agent, _) =>
                  _syncAgentCells(agent, res.staleHours),
            ),
          ],
        ),
      );
    }

    return InMemoryWindowedListView<SyncHealthAgent>(
      controller: _compactController,
      refreshKey: _filterRefreshKey,
      items: filtered,
      onRefresh: _load,
      padding: context.callBodyPadding,
      header: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _summaryBanner(res),
          const SizedBox(height: AppSpacing.lg),
          _controls(filters),
          const SizedBox(height: AppSpacing.lg),
          if (filtered.isEmpty)
            _emptyMessage(
              Icons.filter_list_off_rounded,
              'No agents match the current search or filters.',
            ),
        ],
      ),
      itemBuilder: (_, agent, _) => _AgentRow(
        agent: agent,
        staleHours: res.staleHours,
        onCopyReminder: () => _copyReminder(agent),
      ),
    );
  }

  List<DataCell> _syncAgentCells(SyncHealthAgent agent, int staleHours) {
    final (label, variant, icon) = switch (agent.syncState) {
      'ok' => (
        'Active',
        AppChipVariant.success,
        Icons.check_circle_outline_rounded,
      ),
      'stale' => ('Quiet', AppChipVariant.warning, Icons.schedule_rounded),
      _ => ('Never synced', AppChipVariant.neutral, Icons.cloud_off_rounded),
    };
    final lastSynced = switch (agent.syncState) {
      'ok' => _AgentRow._ago(agent.lastSeenAt),
      'stale' => '${_AgentRow._ago(agent.lastSeenAt)} (>${staleHours}h)',
      _ => 'Never',
    };
    return [
      DataCell(Text(_tableValue(agent.empCode))),
      DataCell(
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 190),
          child: Text(
            agent.name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: context.colors.textPrimary,
              fontSize: 13.5,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
      ),
      DataCell(Text(_tableValue(agent.branchName))),
      DataCell(Text(_tableValue(agent.mobile))),
      DataCell(Text(lastSynced)),
      DataCell(
        Text(
          (agent.appVersion ?? '').trim().isEmpty
              ? '—'
              : 'v${agent.appVersion}',
        ),
      ),
      DataCell(Text(_tableValue(agent.platform))),
      DataCell(
        AppChip(label: label, variant: variant, icon: icon, dense: true),
      ),
      DataCell(
        agent.needsAttention
            ? AppCopyIconButton(
                label: 'reminder',
                value: _reminderText(agent),
                copiedMessage:
                    'Reminder copied — paste it into WhatsApp or SMS for ${agent.name}.',
              )
            : const Text('—'),
      ),
    ];
  }

  String _tableValue(String? value) {
    final text = value?.trim() ?? '';
    return text.isEmpty ? '—' : text;
  }

  Widget _summaryBanner(SyncHealthResult res) {
    final colors = context.colors;
    final s = res.summary;
    final needs = s.needsAttention;
    final accent = needs > 0 ? AppColors.warning : AppColors.success;
    return Container(
      padding: const EdgeInsets.all(AppSpacing.lg),
      decoration: BoxDecoration(
        color: needs > 0
            ? AppColors.warning.withValues(alpha: 0.10)
            : colors.surface,
        borderRadius: BorderRadius.circular(AppRadius.lg),
        border: Border.all(
          color: needs > 0
              ? AppColors.warning.withValues(alpha: 0.24)
              : colors.softBorder,
        ),
        boxShadow: (colors.isDark || needs > 0) ? null : AppShadow.sm,
      ),
      child: Row(
        children: [
          Container(
            width: 38,
            height: 38,
            decoration: BoxDecoration(
              color: accent.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(AppRadius.md),
            ),
            child: Icon(
              needs > 0
                  ? Icons.sync_problem_rounded
                  : Icons.cloud_done_outlined,
              color: accent,
              size: 20,
            ),
          ),
          const SizedBox(width: AppSpacing.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  needs > 0
                      ? '$needs of ${s.total} agents haven’t synced in the last ${res.staleHours}h'
                      : 'All ${s.total} agents synced in the last ${res.staleHours}h',
                  style: TextStyle(
                    color: colors.textPrimary,
                    fontWeight: FontWeight.w800,
                    fontSize: 14.5,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  '${s.ok} active · ${s.stale} quiet · ${s.never} never synced',
                  style: TextStyle(color: colors.textSecondary, fontSize: 12.5),
                ),
                const SizedBox(height: 2),
                // T1 — sync success rate: of agents whose phone HAS synced (ok + quiet), the
                // share currently active. 'never synced' agents are excluded from the denominator
                // (they've never opened the app, so they're a re-onboarding task, not a failure).
                Builder(
                  builder: (_) {
                    final synced = s.ok + s.stale;
                    final label = synced == 0
                        ? 'Sync success rate: — · no agent has synced yet'
                        : 'Sync success rate: ${((s.ok / synced) * 100).round()}% '
                              '· $synced of ${s.total} agents have ever synced';
                    return Text(
                      label,
                      style: TextStyle(
                        color: colors.textSecondary,
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                      ),
                    );
                  },
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // The ONE shared filter toolbar (search + Branch) — same as every list page: equal-height
  // fields, in-field × clear, compact = a Filters button. _filterSpecs() is empty for a
  // non-admin / single-branch, so it gracefully shows just the search.
  Widget _controls(List<FilterSpec> filters) {
    return FilterToolbar(
      searchController: _search,
      searchHint: 'Search by agent, mobile or branch',
      onSearchChanged: (v) => setState(() => _query = v),
      filters: filters,
      externalCompactFilterTrigger: true,
    );
  }

  Widget _emptyMessage(IconData icon, String msg) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.xxl),
      child: Column(
        children: [
          Icon(icon, size: 48, color: context.colors.textSecondary),
          const SizedBox(height: AppSpacing.md),
          Text(
            msg,
            textAlign: TextAlign.center,
            style: TextStyle(color: context.colors.textSecondary, height: 1.4),
          ),
        ],
      ),
    );
  }

  Widget _errorState(String message, [VoidCallback? onRetry]) {
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.all(AppSpacing.xxl),
      children: [
        const SizedBox(height: AppSpacing.xxl),
        const Icon(Icons.cloud_off_rounded, size: 56, color: AppColors.error),
        const SizedBox(height: AppSpacing.lg),
        Text(
          message,
          textAlign: TextAlign.center,
          style: TextStyle(color: context.colors.textPrimary, height: 1.4),
        ),
        const SizedBox(height: AppSpacing.xl),
        Center(
          child: AppButton(
            label: 'Retry',
            icon: Icons.refresh_rounded,
            onPressed: onRetry ?? _load,
            keepLabelOnMobile: true,
          ),
        ),
      ],
    );
  }

  // ── T2: recording match rate tab (state machine; data → RecordingStatsView) ──
  Widget _recordingBody() {
    if (_recLoading && _rec == null) {
      return const BrandLoadingView(message: 'Loading recording match rate…');
    }
    if (_recNotMigrated) {
      return Center(
        child: EmptyState(
          icon: Icons.cloud_off_rounded,
          title: 'Recording stats not set up yet',
          message:
              'Call recording hasn’t been enabled on the server yet. Once it is, match rates '
              'appear here automatically.',
          actionLabel: 'Retry',
          onAction: _loadRecording,
        ),
      );
    }
    if (_recNoBranch) {
      return const Center(
        child: EmptyState(
          icon: Icons.info_outline_rounded,
          title: 'No branch assigned',
          message:
              'Your account has no branch yet. Ask an admin to assign one so you can see '
              'your branch’s recording match rate here.',
        ),
      );
    }
    if (_recError != null) return _errorState(_recError!, _loadRecording);
    final rec = _rec;
    if (rec == null) return const BrandLoadingView();
    return RefreshIndicator(
      onRefresh: _loadRecording,
      child: RecordingStatsView(result: rec),
    );
  }

  // ── T3: storage usage tab (state machine; data → StorageSummaryView) ──
  Widget _storageBody() {
    if (_stoLoading && _sto == null) {
      return const BrandLoadingView(message: 'Loading storage usage…');
    }
    if (_stoNotMigrated) {
      return Center(
        child: EmptyState(
          icon: Icons.cloud_off_rounded,
          title: 'Storage usage not set up yet',
          message:
              'Call recording hasn’t been enabled on the server yet. Once it is, your '
              'storage usage appears here.',
          actionLabel: 'Retry',
          onAction: _loadStorage,
        ),
      );
    }
    if (_stoError != null) return _errorState(_stoError!, _loadStorage);
    final sto = _sto;
    if (sto == null) return const BrandLoadingView();
    return RefreshIndicator(
      onRefresh: _loadStorage,
      child: StorageSummaryView(summary: sto),
    );
  }

  Widget _pipelineBody() {
    if (_pipelineLoading && _pipelines == null) {
      return const BrandLoadingView(message: 'Loading device pipelines…');
    }
    if (_pipelineNotMigrated) {
      return Center(
        child: EmptyState(
          icon: Icons.monitor_heart_outlined,
          title: 'Device pipeline monitoring is not set up yet',
          message:
              'Once the mobile reliability migration is applied, call and movement pipeline health will appear here.',
          actionLabel: 'Retry',
          onAction: _loadPipelines,
        ),
      );
    }
    if (_pipelineError != null) {
      return _errorState(_pipelineError!, _loadPipelines);
    }
    final items = [...?_pipelines?.items]
      ..sort((a, b) {
        final health = (a.isHealthy ? 1 : 0).compareTo(b.isHealthy ? 1 : 0);
        if (health != 0) return health;
        final user = (a.userName ?? '').compareTo(b.userName ?? '');
        return user != 0 ? user : a.pipeline.compareTo(b.pipeline);
      });
    if (items.isEmpty) {
      return RefreshIndicator(
        onRefresh: _loadPipelines,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          children: const [
            SizedBox(height: AppSpacing.xxl),
            EmptyState(
              title: 'No enrolled phones yet',
              message:
                  'Pipeline health appears after an employee opens an updated Android app and the device enrolls.',
            ),
          ],
        ),
      );
    }
    final healthy = items.where((item) => item.isHealthy).length;
    return RefreshIndicator(
      onRefresh: _loadPipelines,
      child: ListView.separated(
        padding: context.callBodyPadding,
        itemCount: items.length + 1,
        separatorBuilder: (_, _) => const SizedBox(height: AppSpacing.md),
        itemBuilder: (context, index) {
          if (index == 0) {
            return _PipelineSummary(healthy: healthy, total: items.length);
          }
          return _MobilePipelineCard(item: items[index - 1]);
        },
      ),
    );
  }
}

class _PipelineSummary extends StatelessWidget {
  const _PipelineSummary({required this.healthy, required this.total});

  final int healthy;
  final int total;

  @override
  Widget build(BuildContext context) {
    final allHealthy = healthy == total;
    return Container(
      padding: const EdgeInsets.all(AppSpacing.lg),
      decoration: BoxDecoration(
        color: context.colors.surface,
        borderRadius: BorderRadius.circular(AppRadius.lg),
        border: Border.all(color: context.colors.softBorder),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            allHealthy
                ? Icons.monitor_heart_outlined
                : Icons.warning_amber_rounded,
            color: allHealthy ? AppColors.success : AppColors.warning,
          ),
          const SizedBox(width: AppSpacing.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '$healthy of $total pipelines healthy',
                  style: TextStyle(
                    color: context.colors.textPrimary,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: AppSpacing.xs),
                Text(
                  'Call metadata, recording upload, movement collection and movement upload are checked separately. A phone with no new calls can still be healthy.',
                  style: TextStyle(
                    color: context.colors.textSecondary,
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
}

class _MobilePipelineCard extends StatelessWidget {
  const _MobilePipelineCard({required this.item});

  final MobilePipelineHealth item;

  @override
  Widget build(BuildContext context) {
    final code = item.statusCode?.trim().toLowerCase() ?? 'unknown';
    // Audit 26-Aug-2026 (P1-8). The contract requires a SEMANTIC chip, but only three codes were
    // mapped — so every real outage the native reporter emits (error, stale_sim, token_expired,
    // office_sim_unset, phone_not_communicating) fell through to a neutral "?" chip and read as
    // benign to an admin. Every value in the shared MOBILE_STATUS_CODES contract is now graded.
    final (variant, icon) = item.isHealthy
        ? (AppChipVariant.success, Icons.check_circle_outline_rounded)
        : switch (code) {
            // Collection is stopped or the phone is unreachable — nothing is arriving.
            'failed' ||
            'error' ||
            'permission_denied' ||
            'token_expired' ||
            'stale_sim' ||
            'office_sim_unset' ||
            'phone_not_communicating' ||
            'local_storage_full' => (
              AppChipVariant.danger,
              Icons.error_outline_rounded,
            ),
            // Working but impaired, or waiting on a condition that clears by itself.
            'degraded' ||
            'retrying' ||
            'low_battery' ||
            'network_unavailable' ||
            'gps_unavailable' => (
              AppChipVariant.warning,
              Icons.warning_amber_rounded,
            ),
            // Deliberate states — a person switched this off; not a fault to alarm about.
            'paused' || 'stopped_by_user' => (
              AppChipVariant.neutral,
              Icons.pause_circle_outline_rounded,
            ),
            _ => (AppChipVariant.neutral, Icons.help_outline_rounded),
          };
    final statusLabel = item.isHealthy && item.backlogCount == 0
        ? 'Healthy · no backlog'
        : _statusLabel(code);
    final reason = item.reasonCode == null ? null : _humanize(item.reasonCode!);
    // Audit 26-Aug-2026 (P1-22). The backend returns both blocker flags and this model used to
    // discard them, so the two settings that silently kill background sync were invisible to the
    // admin who has to tell the agent what to fix.
    final blockers = <String>[
      if (item.backgroundRestricted) 'Background use restricted',
      if (item.dataSaverBlocked) 'Data Saver blocking sync',
    ];
    return Container(
      padding: const EdgeInsets.all(AppSpacing.lg),
      decoration: BoxDecoration(
        color: context.colors.surface,
        borderRadius: BorderRadius.circular(AppRadius.lg),
        border: Border.all(color: context.colors.softBorder),
        boxShadow: context.colors.isDark ? null : AppShadow.sm,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            spacing: AppSpacing.sm,
            runSpacing: AppSpacing.sm,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                item.userName ?? 'This phone',
                style: TextStyle(
                  color: context.colors.textPrimary,
                  fontWeight: FontWeight.w800,
                ),
              ),
              EmployeeCodeChip(item.empCode),
              AppChip(label: statusLabel, variant: variant, icon: icon),
            ],
          ),
          const SizedBox(height: AppSpacing.sm),
          Text(
            item.pipelineLabel,
            style: TextStyle(
              color: AppColors.primary,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: AppSpacing.md),
          Wrap(
            spacing: AppSpacing.xl,
            runSpacing: AppSpacing.sm,
            children: [
              _PipelineFact(
                label: 'Last contact',
                value: _ago(item.heartbeatAt),
              ),
              _PipelineFact(
                label: 'Last success',
                value: _ago(item.lastSuccessAt),
              ),
              _PipelineFact(label: 'Backlog', value: '${item.backlogCount}'),
              if (item.backlogAgeSeconds != null)
                _PipelineFact(
                  label: 'Oldest waiting',
                  value: _duration(item.backlogAgeSeconds!),
                ),
              if (item.appVersion != null)
                _PipelineFact(label: 'App', value: 'v${item.appVersion}'),
              if (item.apiVersion != null)
                _PipelineFact(label: 'API', value: item.apiVersion!),
              if (item.bootGeneration != null)
                _PipelineFact(
                  label: 'Phone boot',
                  value: '${item.bootGeneration}',
                ),
            ],
          ),
          if (blockers.isNotEmpty) ...[
            const SizedBox(height: AppSpacing.md),
            Text(
              blockers.join(' · '),
              style: const TextStyle(
                color: AppColors.error,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
          if (reason != null || item.batteryRestricted) ...[
            const SizedBox(height: AppSpacing.sm),
            Text(
              [
                ?reason,
                // NOT Android's "Restricted" mode — this flag only means the app is not exempt
                // from battery optimisation, which is the normal Optimized state on nearly every
                // healthy phone. Wording it as "restricted" made admins chase a non-problem while
                // the real blocker above went unreported (audit 26-Aug-2026, P1-9).
                if (item.batteryRestricted) 'Battery optimised',
              ].join(' · '),
              style: TextStyle(
                color: variant == AppChipVariant.danger
                    ? AppColors.error
                    : context.colors.textSecondary,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ],
      ),
    );
  }

  /// Plain-English status. `_humanize` alone produced machine copy an admin cannot act on
  /// ("Office sim unset", "Stale sim", "Phone not communicating"), so the known contract codes
  /// get a written label and anything unrecognised still degrades gracefully.
  static String _statusLabel(String code) => switch (code) {
    'office_sim_unset' => 'Office SIM not selected',
    'stale_sim' => 'Office SIM not found',
    'phone_not_communicating' => 'Phone not communicating',
    'permission_denied' => 'Permission denied',
    'token_expired' => 'Sign-in expired',
    'network_unavailable' => 'No network',
    'local_storage_full' => 'Phone storage full',
    'gps_unavailable' => 'Location unavailable',
    'low_battery' => 'Waiting for battery',
    'stopped_by_user' => 'Stopped by user',
    'error' => 'Not working',
    _ => _humanize(code),
  };

  static String _humanize(String value) {
    final normalized = value.trim().replaceAll('_', ' ');
    if (normalized.isEmpty) return 'Unknown';
    return '${normalized[0].toUpperCase()}${normalized.substring(1)}';
  }

  static String _ago(DateTime? value) {
    if (value == null) return 'Never';
    final age = DateTime.now().difference(value.toLocal());
    if (age.isNegative || age.inMinutes < 1) return 'Just now';
    if (age.inHours < 1) return '${age.inMinutes}m ago';
    if (age.inDays < 1) return '${age.inHours}h ago';
    return '${age.inDays}d ago';
  }

  static String _duration(int seconds) {
    final duration = Duration(seconds: seconds);
    if (duration.inDays > 0) return '${duration.inDays}d';
    if (duration.inHours > 0) return '${duration.inHours}h';
    if (duration.inMinutes > 0) return '${duration.inMinutes}m';
    return '${duration.inSeconds}s';
  }
}

class _PipelineFact extends StatelessWidget {
  const _PipelineFact({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 132,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: TextStyle(
              color: context.colors.textSecondary,
              fontSize: 11.5,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: context.colors.textPrimary,
              fontWeight: FontWeight.w700,
              fontSize: 13,
            ),
          ),
        ],
      ),
    );
  }
}

/// T2 — the recording match-rate tab CONTENT (data state). Pure presentation over a
/// [RecordingStatsResult] so it renders without the AppShell chrome and is unit-testable.
/// A null match rate (no eligible calls) renders "no recordable calls", NEVER a misleading 0%.
class RecordingStatsView extends StatelessWidget {
  const RecordingStatsView({super.key, required this.result});

  final RecordingStatsResult result;

  @override
  Widget build(BuildContext context) {
    final rec = result;
    final branchesWithData = rec.branches.where((b) => b.eligible > 0).toList();
    return ListView(
      padding: context.callBodyPadding,
      children: [
        Text(
          'Of the calls that COULD be recorded (answered incoming/outgoing, 3s or longer) in '
          'the last ${rec.windowDays} days, the share that have a saved recording. 35–45% is '
          'normal on Android — many phones (e.g. Pixel, Nothing) can’t record calls at all.',
          style: TextStyle(color: context.colors.textSecondary, height: 1.35),
        ),
        const SizedBox(height: AppSpacing.lg),
        _overallCard(context, rec),
        if (branchesWithData.length > 1) ...[
          const SizedBox(height: AppSpacing.lg),
          Text(
            'By branch',
            style: TextStyle(
              color: context.colors.textPrimary,
              fontWeight: FontWeight.w800,
              fontSize: 14,
            ),
          ),
          const SizedBox(height: AppSpacing.md),
          for (final b in branchesWithData)
            _rateBar(
              context,
              b.branchName ?? 'Unassigned',
              b.matchRate,
              b.matched,
              b.eligible,
            ),
        ],
        const SizedBox(height: AppSpacing.lg),
        _pipelineCard(context, rec.pipeline),
      ],
    );
  }

  Widget _overallCard(BuildContext context, RecordingStatsResult rec) {
    final colors = context.colors;
    final rate = rec.matchRate;
    final pct = rate == null ? null : (rate * 100).round();
    return Container(
      padding: const EdgeInsets.all(AppSpacing.lg),
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(AppRadius.lg),
        border: Border.all(color: colors.softBorder),
        boxShadow: colors.isDark ? null : AppShadow.sm,
      ),
      child: Row(
        children: [
          Container(
            width: 38,
            height: 38,
            decoration: BoxDecoration(
              color: AppColors.primary.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(AppRadius.md),
            ),
            child: const Icon(
              Icons.graphic_eq_rounded,
              color: AppColors.primary,
              size: 20,
            ),
          ),
          const SizedBox(width: AppSpacing.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  pct == null ? 'No recordable calls yet' : 'Match rate: $pct%',
                  style: TextStyle(
                    color: colors.textPrimary,
                    fontWeight: FontWeight.w800,
                    fontSize: 16,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  pct == null
                      ? 'No answered incoming/outgoing calls in the window yet.'
                      : '${rec.matched} of ${rec.eligible} recordable calls have a recording',
                  style: TextStyle(color: colors.textSecondary, fontSize: 12.5),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// A labelled proportional bar — accessible (Semantics) and readable on a phone, unlike a
  /// chart-only canvas. fl_chart is available, but a bar list reads better at 360px and never
  /// renders data the screen-reader can’t reach.
  Widget _rateBar(
    BuildContext context,
    String label,
    double? rate,
    int matched,
    int eligible,
  ) {
    final colors = context.colors;
    final pct = rate == null ? null : (rate * 100).round();
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.md),
      child: Semantics(
        label: pct == null
            ? '$label: no recordable calls yet'
            : '$label: $pct percent, $matched of $eligible recordable calls have a recording',
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: colors.textPrimary,
                      fontWeight: FontWeight.w600,
                      fontSize: 13,
                    ),
                  ),
                ),
                Text(
                  pct == null ? '—' : '$pct%',
                  style: TextStyle(
                    color: colors.textPrimary,
                    fontWeight: FontWeight.w700,
                    fontSize: 13,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            ClipRRect(
              borderRadius: BorderRadius.circular(AppRadius.pill),
              child: Container(
                height: 8,
                color: colors.surfaceMuted,
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: FractionallySizedBox(
                    widthFactor: (rate ?? 0).clamp(0.0, 1.0),
                    child: Container(color: AppColors.primary),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 2),
            Text(
              pct == null
                  ? 'No recordable calls yet'
                  : '$matched of $eligible recordable calls',
              style: TextStyle(color: colors.textSecondary, fontSize: 11.5),
            ),
          ],
        ),
      ),
    );
  }

  Widget _pipelineCard(BuildContext context, RecordingPipeline p) {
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
          Text(
            'Upload pipeline · last 30 days',
            style: TextStyle(
              color: colors.textPrimary,
              fontWeight: FontWeight.w700,
              fontSize: 13,
            ),
          ),
          const SizedBox(height: AppSpacing.sm),
          Wrap(
            spacing: AppSpacing.sm,
            runSpacing: AppSpacing.sm,
            children: [
              _pipeChip('Saved', p.active, AppColors.success),
              _pipeChip('Uploading', p.pending, colors.textSecondary),
              _pipeChip(
                'Failed',
                p.failed,
                p.failed > 0 ? AppColors.warning : colors.textSecondary,
              ),
              _pipeChip('Expired', p.deleted, colors.textTertiary),
            ],
          ),
        ],
      ),
    );
  }

  Widget _pipeChip(String label, int n, Color accent) {
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.sm,
        vertical: 4,
      ),
      decoration: BoxDecoration(
        color: accent.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(AppRadius.pill),
      ),
      child: Text(
        '$label $n',
        style: TextStyle(
          color: accent,
          fontWeight: FontWeight.w700,
          fontSize: 11.5,
        ),
      ),
    );
  }
}

/// T3 — the storage tab CONTENT. Pure presentation over a [StorageSummary]: distinct
/// not-enabled / no-recordings / data states, never a blank screen or a misleading "0 MB".
/// No quota bar — the plan has no storage cap, so a bar would imply a limit that doesn't exist.
class StorageSummaryView extends StatelessWidget {
  const StorageSummaryView({super.key, required this.summary});

  final StorageSummary summary;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final sto = summary;
    if (!sto.r2Configured) {
      return ListView(
        padding: const EdgeInsets.all(AppSpacing.xl),
        children: const [
          SizedBox(height: AppSpacing.xxl),
          EmptyState(
            icon: Icons.cloud_off_rounded,
            title: 'Recording storage isn’t enabled',
            message:
                'Call-recording storage isn’t set up for your workspace yet. Once it’s '
                'enabled, the space your recordings use will show here.',
          ),
        ],
      );
    }
    return ListView(
      padding: context.callBodyPadding,
      children: [
        Text(
          'How much space your saved call recordings use. Informational only — your plan has '
          'no storage cap.',
          style: TextStyle(color: colors.textSecondary, height: 1.35),
        ),
        const SizedBox(height: AppSpacing.lg),
        Container(
          padding: const EdgeInsets.all(AppSpacing.xl),
          decoration: BoxDecoration(
            color: colors.surface,
            borderRadius: BorderRadius.circular(AppRadius.lg),
            border: Border.all(color: colors.softBorder),
            boxShadow: colors.isDark ? null : AppShadow.sm,
          ),
          child: Row(
            children: [
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: AppColors.primary.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(AppRadius.md),
                ),
                child: const Icon(
                  Icons.sd_storage_outlined,
                  color: AppColors.primary,
                  size: 22,
                ),
              ),
              const SizedBox(width: AppSpacing.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      sto.recordingCount == 0
                          ? 'No recordings stored yet'
                          : _fmtBytes(sto.totalBytes),
                      style: TextStyle(
                        color: colors.textPrimary,
                        fontWeight: FontWeight.w800,
                        fontSize: context.prominentValueSize,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      sto.recordingCount == 0
                          ? 'Recordings will appear here as your agents sync calls.'
                          : 'across ${sto.recordingCount} '
                                'recording${sto.recordingCount == 1 ? '' : 's'}',
                      style: TextStyle(
                        color: colors.textSecondary,
                        fontSize: 13,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        if (sto.unsizedCount > 0) ...[
          const SizedBox(height: AppSpacing.md),
          Text(
            'Approximate — ${sto.unsizedCount} recording${sto.unsizedCount == 1 ? '' : 's'} '
            'didn’t report a size and aren’t counted in the total.',
            style: TextStyle(color: colors.textSecondary, fontSize: 12),
          ),
        ],
        // Day 97 — be honest about auto-deletion so a shrinking storage count reads as
        // by-design, not a bug. Exempt tenants (regulated industries) see the kept-forever copy.
        const SizedBox(height: AppSpacing.md),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(
              Icons.info_outline_rounded,
              size: 14,
              color: colors.textSecondary,
            ),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                sto.retentionDays == null
                    ? 'Recordings are kept indefinitely for your workspace.'
                    : 'Recordings are automatically deleted ${sto.retentionDays} days after '
                          'they’re saved, so storage stays in check. Star a call to keep its recording.',
                style: TextStyle(
                  color: colors.textSecondary,
                  fontSize: 12,
                  height: 1.35,
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }

  static String _fmtBytes(int bytes) {
    if (bytes <= 0) return '0 MB';
    const units = ['B', 'KB', 'MB', 'GB', 'TB'];
    double v = bytes.toDouble();
    var u = 0;
    while (v >= 1024 && u < units.length - 1) {
      v /= 1024;
      u += 1;
    }
    final s = (v >= 100 || u == 0)
        ? v.toStringAsFixed(0)
        : v.toStringAsFixed(1);
    return '$s ${units[u]}';
  }
}

/// One agent row: name + branch/mobile, a neutral "last synced" line, a state chip, and (for
/// quiet/never-synced agents) a copyable re-onboarding reminder.
class _AgentRow extends StatelessWidget {
  const _AgentRow({
    required this.agent,
    required this.staleHours,
    required this.onCopyReminder,
  });

  final SyncHealthAgent agent;
  final int staleHours;
  final VoidCallback onCopyReminder;

  static String _ago(DateTime? dt) {
    if (dt == null) return 'never';
    final diff = DateTime.now().difference(dt);
    if (diff.isNegative) return 'just now';
    if (diff.inMinutes < 1) return 'just now';
    if (diff.inMinutes < 60) return '${diff.inMinutes}m ago';
    if (diff.inHours < 24) return '${diff.inHours}h ago';
    if (diff.inDays < 30) return '${diff.inDays}d ago';
    return '${(diff.inDays / 30).floor()}mo ago';
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final (
      Color accent,
      String chipLabel,
      IconData chipIcon,
    ) = switch (agent.syncState) {
      'ok' => (AppColors.success, 'Active', Icons.check_circle_outline_rounded),
      'stale' => (AppColors.warning, 'Quiet', Icons.schedule_rounded),
      _ => (colors.textTertiary, 'Never synced', Icons.cloud_off_rounded),
    };
    final lastLine = switch (agent.syncState) {
      'ok' => 'Last synced ${_ago(agent.lastSeenAt)}',
      'stale' =>
        'Last synced ${_ago(agent.lastSeenAt)} · quiet for over ${staleHours}h',
      _ => 'No device has synced calls yet',
    };

    return Container(
      padding: const EdgeInsets.all(AppSpacing.lg),
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(AppRadius.lg),
        border: Border.all(color: colors.border),
        boxShadow: colors.isDark ? null : AppShadow.cardRest,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 40,
                height: 40,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: accent.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(AppRadius.md),
                ),
                child: Icon(chipIcon, size: 20, color: accent),
              ),
              const SizedBox(width: AppSpacing.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // §1.1.12 — employee identity: code + name together.
                    Wrap(
                      spacing: AppSpacing.xs,
                      runSpacing: AppSpacing.xs,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(
                          agent.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: colors.textPrimary,
                            fontWeight: FontWeight.w700,
                            fontSize: 15,
                          ),
                        ),
                        if ((agent.empCode ?? '').trim().isNotEmpty) ...[
                          EmployeeCodeChip(agent.empCode, dense: true),
                        ],
                      ],
                    ),
                    const SizedBox(height: 2),
                    Text(
                      lastLine,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: colors.textSecondary,
                        fontSize: 13,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              _stateChip(accent, chipLabel),
            ],
          ),
          const SizedBox(height: AppSpacing.md),
          Wrap(
            spacing: AppSpacing.sm,
            runSpacing: AppSpacing.sm,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if ((agent.branchName ?? '').isNotEmpty)
                _metaChip(context, Icons.apartment_outlined, agent.branchName!),
              if ((agent.mobile ?? '').isNotEmpty)
                _metaChip(context, Icons.phone_outlined, agent.mobile!),
              if ((agent.appVersion ?? '').isNotEmpty)
                _metaChip(
                  context,
                  Icons.smartphone_outlined,
                  'v${agent.appVersion}',
                ),
              if (agent.needsAttention)
                _CopyReminderButton(onPressed: onCopyReminder),
            ],
          ),
        ],
      ),
    );
  }

  Widget _stateChip(Color accent, String label) {
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.sm,
        vertical: 4,
      ),
      decoration: BoxDecoration(
        color: accent.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(AppRadius.pill),
      ),
      child: Text(
        label,
        style: TextStyle(
          color: accent,
          fontWeight: FontWeight.w700,
          fontSize: 11.5,
        ),
      ),
    );
  }

  Widget _metaChip(BuildContext context, IconData icon, String text) {
    final colors = context.colors;
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.sm,
        vertical: 4,
      ),
      decoration: BoxDecoration(
        color: colors.surfaceMuted,
        borderRadius: BorderRadius.circular(AppRadius.pill),
        border: Border.all(color: colors.border),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 13, color: colors.textSecondary),
          const SizedBox(width: AppSpacing.xs),
          Text(
            text,
            style: TextStyle(
              color: colors.textSecondary,
              fontSize: 11.5,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}

class _CopyReminderButton extends StatelessWidget {
  const _CopyReminderButton({required this.onPressed});

  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onPressed,
        borderRadius: BorderRadius.circular(AppRadius.pill),
        child: Container(
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.sm,
            vertical: 4,
          ),
          decoration: BoxDecoration(
            color: AppColors.primary.withValues(alpha: 0.10),
            borderRadius: BorderRadius.circular(AppRadius.pill),
            border: Border.all(
              color: AppColors.primary.withValues(alpha: 0.20),
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: const [
              Icon(
                Icons.content_copy_rounded,
                size: 13,
                color: AppColors.primary,
              ),
              SizedBox(width: AppSpacing.xs),
              Text(
                'Copy reminder',
                style: TextStyle(
                  color: AppColors.primary,
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
