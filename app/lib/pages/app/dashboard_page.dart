import 'package:anvatrix_ds/anvatrix_ds.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import '../../core/oem_setup_tour.dart';
import '../../core/responsive.dart';
import '../../core/snackbars.dart';
import '../../core/nav_source.dart';
import '../../core/theme.dart';
import '../../models/dashboard_data.dart';
import '../../services/call_log_bridge.dart';
import '../../services/dashboard_api.dart';
import '../../services/sync_health_api.dart';
import '../../services/task_api.dart';
import '../../state/app_state.dart';
import '../../widgets/app_button.dart';
import '../../widgets/brand_loading_view.dart';
import '../../widgets/anv_stat_tile.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/liquid_glass.dart';
import '../../widgets/stage_chip.dart';
import '../../widgets/stat_grid.dart';
import 'app_shell.dart';

/// The page body's own box, so a test can read the band gutter it was given
/// rather than its position on screen (`D-393`).
const Key salesOverviewBodyKey = ValueKey<String>('sales-overview-body');

/// Home dashboard (apptask Day-24 · §7.9) — KPIs, pipeline split, today's tasks,
/// recent leads, and 30-day source ROI. One `GET /v1/dashboard` call, RLS-scoped.
///
/// Day-11 redesign: crisp solid surfaces (the muddy "liquid glass" was removed),
/// soft accent-tinted icon tiles, and full light/dark support via `context.colors`.
class DashboardPage extends StatefulWidget {
  const DashboardPage({super.key});

  @override
  State<DashboardPage> createState() => _DashboardPageState();
}

class _DashboardPageState extends State<DashboardPage> {
  DashboardData? _data;
  bool _loading = true;
  String? _error;
  bool _didFetch = false;

  final Set<String> _doneTaskIds = {}; // optimistically-completed task ids
  final Set<String> _busyTaskIds = {};

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_didFetch) {
      _didFetch = true;
      _load();
    }
  }

  Future<void> _load() async {
    setState(() {
      _loading = _data == null;
      _error = null;
    });
    try {
      final d = await context.read<DashboardApi>().load();
      if (!mounted) return;
      setState(() {
        _data = d;
        _doneTaskIds.clear();
        _loading = false;
      });
    } on DioException catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error =
            (e.type == DioExceptionType.connectionError ||
                e.type == DioExceptionType.connectionTimeout)
            ? 'Could not reach the backend. Is the server running?'
            : 'Could not load the dashboard. Pull to refresh or try again.';
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'Could not load the dashboard. Pull to refresh or try again.';
      });
    }
  }

  Future<void> _completeTask(DashTask t) async {
    if (_busyTaskIds.contains(t.id)) return;
    setState(() => _busyTaskIds.add(t.id));
    try {
      await context.read<TaskApi>().setStatus(t.id, 'completed');
      if (!mounted) return;
      setState(() {
        _doneTaskIds.add(t.id);
        _busyTaskIds.remove(t.id);
      });
      AppSnack.success(context, 'Task marked complete.');
    } catch (_) {
      if (!mounted) return;
      setState(() => _busyTaskIds.remove(t.id));
      AppSnack.error(context, 'Could not complete the task. Please try again.');
    }
  }

  @override
  Widget build(BuildContext context) {
    return AppShell(
      activeNav: 'dashboard',
      // Fixed standard header (plain title at pageHeaderPadding) above the scroll —
      // not a card inside it (matches Call report / Users).
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(padding: context.pageHeaderPadding, child: _header()),
          Expanded(child: _body()),
        ],
      ),
    );
  }

  Widget _body() {
    if (_loading) {
      return const BrandLoadingView(message: 'Loading your dashboard...');
    }
    if (_error != null) {
      return _scrollCenter(
        EmptyState(
          icon: Icons.cloud_off_outlined,
          title: 'Could not load the dashboard',
          message: _error,
          actionLabel: 'Retry',
          onAction: _load,
        ),
      );
    }
    final d = _data!;
    final stageTotal = d.stageCounts.values.fold<int>(0, (a, b) => a + b);
    // Truly-empty workspace → a single welcoming first-run state with a CTA.
    if (stageTotal == 0 && d.recentLeads.isEmpty && d.tasks.isEmpty) {
      return _scrollCenter(
        EmptyState(
          icon: Icons.dashboard_customize_outlined,
          title: 'Your dashboard is ready',
          message:
              'Add your first lead to see KPIs, pipeline and activity here.',
          actionLabel: 'Add lead',
          onAction: () => context.push('/app/leads/new'),
          secondaryActionLabel: 'Import from Excel',
          onSecondaryAction: () => context.push('/app/import'),
        ),
      );
    }
    return RefreshIndicator(
      onRefresh: _load,
      // The gutter is banded by the contract now, so this no longer needs a
      // LayoutBuilder to pick between two magic widths.
      child: Builder(
        builder: (_) {
          return ListView(
            key: salesOverviewBodyKey,
            // `56:503` pads 28/24, `66:1373` pads 20/24 and `600:19445` pads
            // 16/14 — three bands, three gutters, where this used to be a flat
            // 12 or 24 (`D-393`).
            padding: _bodyPadding,
            children: [
              // Day 92: dismissible call-sync setup nudge. Self-gating — renders
              // nothing unless a CRM user is on an at-risk Android OEM that still
              // needs Auto-start, and not yet dismissed (its own top gap when shown).
              const _CallSyncCallout(),
              // Day 93: admin-facing nudge — how many agents may have stopped syncing.
              // Self-gating (admins only, hidden when everyone is synced); links to the
              // full Call sync activity view.
              const _SyncHealthCallout(),
              SizedBox(height: _bodyGap),
              _anim(_kpiRow(d), 40),
              SizedBox(height: _bodyGap),
              _anim(_dashboardGrid(d), 80),
            ],
          );
        },
      ),
    );
  }

  String get _band => anvBandFor(MediaQuery.sizeOf(context).width).name;

  EdgeInsets get _bodyPadding {
    final double x = switch (_band) {
      'mobile' => AnvComponentGeometry.overviewPadXMobile,
      'tablet' => AnvComponentGeometry.overviewPadXTablet,
      _ => AnvComponentGeometry.overviewPadXDesktop,
    };
    final double y = _band == 'mobile'
        ? AnvComponentGeometry.overviewPadYMobile
        : AnvComponentGeometry.overviewPadYDesktop;
    return EdgeInsets.fromLTRB(x, y, x, y);
  }

  /// The gap between the body's sections — `56:503` and `66:1373` set 16,
  /// `600:19445` sets 12.
  double get _bodyGap => _band == 'mobile'
      ? AnvComponentGeometry.overviewGapMobile
      : AnvComponentGeometry.overviewGap;

  Widget _scrollCenter(Widget child) {
    return LayoutBuilder(
      builder: (ctx, c) => RefreshIndicator(
        onRefresh: _load,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          children: [
            ConstrainedBox(
              constraints: BoxConstraints(minHeight: c.maxHeight),
              child: Center(child: child),
            ),
          ],
        ),
      ),
    );
  }

  Widget _anim(Widget c, int delayMs) => c
      .animate()
      .fadeIn(duration: AppDuration.entrance, delay: delayMs.ms)
      .slideY(
        begin: 0.06,
        end: 0,
        duration: AppDuration.entrance,
        delay: delayMs.ms,
        curve: AppCurve.standard,
      );

  // ── header ──────────────────────────────────────────────────────────────────
  Widget _header() {
    // `288:13958` says it in as many words: "the rail, breadcrumb and H1 all
    // use this route's IA capability label, Sales overview
    // (tools/ia-model.json:275); the shipped page renders Text('Dashboard') —
    // one rename to apply, not a per-band choice" (`D-393`).
    return Text(
      'Sales overview',
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        fontSize: context.pageTitleSize,
        fontWeight: FontWeight.w800,
        color: context.colors.textPrimary,
      ),
    );
  }

  // ── KPIs ──────────────────────────────────────────────────────────────────
  /// `56:507` / `66:1377` / `600:19446` — three `Stat tile` instances, and on
  /// THIS screen they lead with the number: all fifteen instances in the
  /// Sales-overview family put the 32/Bold value above the 13/Medium label
  /// where the other thirty-nine in the file do the opposite (`D-393`).
  ///
  /// The legacy tile was a `LiquidGlassSurface` with an accent-tinted 34px icon
  /// and a coloured glow. The component draws none of that.
  Widget _kpiRow(DashboardData d) {
    final List<Widget> cards = <Widget>[
      _statTile('today', 'Today leads', d.newToday),
      _statTile('this-week', 'This week leads', d.newWeek),
      _statTile('this-month', 'This month leads', d.newMonth),
    ];
    return StatGrid(
      // `56:507` is 12 apart; `600:19446` stacks at 8.
      spacing: _band == 'mobile'
          ? AnvComponentGeometry.overviewStatGapMobile
          : AnvComponentGeometry.overviewStatGap,
      children: cards,
    );
  }

  /// `id` is the tile's key and is deliberately NOT derived from the label:
  /// the keys are a contract other tests pin, and the frame's copy
  /// ("Today leads") is not the same string the old key was built from
  /// ("Today").
  Widget _statTile(String id, String label, int value) => AnvStatTile(
    key: ValueKey<String>('dashboard-kpi-$id'),
    label: label,
    value: _compactCount(value),
    // `I56:508;17:24` — the same caption on all three tiles, because the whole
    // row goes to the same place.
    caption: 'Tap to review',
    valueFirst: true,
    // An empty workspace shows a dash on `text/tertiary` rather than a 0 that
    // reads as a measured zero (`17:29`).
    state: value == 0 ? AnvStatTileState.empty : AnvStatTileState.normal,
    onTap: () => context.go('/app'),
  );

  Widget _dashboardGrid(DashboardData d) {
    return LayoutBuilder(
      builder: (_, constraints) {
        if (constraints.maxWidth < 900) {
          return Column(
            children: [
              _pipelineCard(d),
              const SizedBox(height: AppSpacing.lg),
              _tasksCard(d),
              const SizedBox(height: AppSpacing.lg),
              _recentCard(d),
              const SizedBox(height: AppSpacing.lg),
              _sourcesCard(d),
            ],
          );
        }
        final twoColumnCardWidth = (constraints.maxWidth - AppSpacing.lg) / 2;
        // Wide branch must clear the tallest content in a paired row: the Recent
        // leads card's two two-line rows (name + "Xd ago") need ~192px, so 184
        // overflowed by 8px — 196 fits with a small margin. Narrow (208) already
        // had the room.
        //
        // Both numbers were measured at 100% text, so they have to ride the
        // reader's text scale or the card stops being tall enough for its own
        // contents: at 1023px with 130% text the paired cards overflowed by
        // 10px at the bottom. `scale(14)/14` is the ratio at the body size, so
        // a reader on the default scale gets exactly 208/196 as before.
        final textScale = MediaQuery.textScalerOf(context).scale(14) / 14;
        final cardHeight =
            (twoColumnCardWidth < 620 ? 208.0 : 196.0) * textScale;
        // `headerMayWrap: false` — a card in this branch is pinned to
        // `cardHeight`, so a header that grew to a second line would push its
        // own contents out of the bottom. Here the single-line header with an
        // ellipsised title is the correct degradation; the stacked branch above
        // has no such ceiling and lets the header wrap instead.
        return Column(
          children: [
            _dashboardRow(
              height: cardHeight,
              left: _pipelineCard(d, headerMayWrap: false),
              right: _sourcesCard(d, headerMayWrap: false),
            ),
            const SizedBox(height: AppSpacing.lg),
            _dashboardRow(
              height: cardHeight,
              left: _tasksCard(d, headerMayWrap: false),
              right: _recentCard(d, headerMayWrap: false),
            ),
          ],
        );
      },
    );
  }

  Widget _dashboardRow({
    required double height,
    required Widget left,
    required Widget right,
  }) {
    return SizedBox(
      height: height,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(child: left),
          const SizedBox(width: AppSpacing.lg),
          Expanded(child: right),
        ],
      ),
    );
  }

  // ── shared card shell ───────────────────────────────────────────────────────
  Widget _card({
    required String title,
    required IconData icon,
    required Color accent,
    required Widget child,
    Widget? trailing,
    Key? cardKey,
    bool headerMayWrap = true,
  }) {
    final colors = context.colors;
    final Widget iconTile = Container(
      width: 32,
      height: 32,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: accent.withValues(alpha: colors.isDark ? 0.20 : 0.12),
        borderRadius: BorderRadius.circular(AppRadius.sm),
        border: Border.all(color: accent.withValues(alpha: 0.20)),
      ),
      child: Icon(icon, size: 18, color: _onTint(accent, colors)),
    );
    final Widget titleText = Text(
      title,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        fontWeight: FontWeight.w800,
        color: colors.textPrimary,
        letterSpacing: 0,
      ),
    );

    // G7 reflow. The header was a single Row of [icon, title, trailing] with
    // only the title flexible, so when the trailing actions alone were wider
    // than the card there was nowhere for the overflow to go: it spilled by
    // 41px at 320px, and by 101/46/31px at 320/375/390 with 130% text.
    //
    // Where the card is free to grow (the stacked branch of `_dashboardGrid`)
    // the header is a Wrap: one run lays out exactly as the Row did — title
    // left, trailing hard right, because `spaceBetween` puts the free space
    // between them — and only a line that genuinely cannot hold both drops the
    // trailing onto its own run. Where the card is pinned to a fixed height,
    // `headerMayWrap: false` keeps the Row: there a second run would push the
    // card's own contents out of the bottom, so ellipsising the title is the
    // right degradation instead.
    final Widget header = headerMayWrap
        ? Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: AppSpacing.sm,
            runSpacing: AppSpacing.sm,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  iconTile,
                  const SizedBox(width: AppSpacing.sm),
                  // Flexible, not Expanded: a Wrap bounds each run by the card,
                  // so the title still ellipsises rather than running off it,
                  // but it no longer claims the whole line.
                  Flexible(child: titleText),
                ],
              ),
              ?trailing,
            ],
          )
        : Row(
            children: [
              iconTile,
              const SizedBox(width: AppSpacing.sm),
              Expanded(child: titleText),
              ?trailing,
            ],
          );

    return SizedBox(
      key: cardKey,
      width: double.infinity,
      child: _Hoverable(
        builder: (hover) => LiquidGlassSurface(
          accent: accent,
          hover: hover,
          padding: const EdgeInsets.all(AppSpacing.lg),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              header,
              const SizedBox(height: AppSpacing.md),
              child,
            ],
          ),
        ),
      ),
    );
  }

  Widget _viewAll(String route, {Color accent = AppColors.primary}) {
    return LiquidGlassPill(
      label: 'View all',
      accent: accent,
      ink: _strongInk(accent),
      selected: false,
      onTap: () => context.go(route),
      height: 32,
      horizontalPadding: 10,
      fontSize: 12.5,
      leading: Icon(
        Icons.arrow_forward_rounded,
        size: 15,
        color: context.colors.textSecondary,
      ),
    );
  }

  // ── pipeline ────────────────────────────────────────────────────────────────
  Widget _pipelineCard(DashboardData d, {bool headerMayWrap = true}) {
    const order = ['lead', 'opportunity', 'customer', 'won', 'lost'];
    final total = d.stageCounts.values.fold<int>(0, (a, b) => a + b);
    return _card(
      cardKey: const ValueKey('dashboard-pipeline-card'),
      headerMayWrap: headerMayWrap,
      title: 'Pipeline',
      icon: Icons.view_kanban_outlined,
      accent: AppColors.accentViolet,
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          // Flexible so the count yields before the row can overflow its run —
          // the "View all" pill is a shared component with a fixed intrinsic
          // width, so it is the count that has to give.
          Flexible(
            child: Text(
              '$total total',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: context.colors.textSecondary,
                fontSize: 12.5,
              ),
            ),
          ),
          const SizedBox(width: AppSpacing.sm),
          _viewAll('/app/pipeline', accent: AppColors.accentViolet),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _pipelineBar(order, d.stageCounts, total),
          const SizedBox(height: AppSpacing.md),
          Wrap(
            spacing: AppSpacing.sm,
            runSpacing: AppSpacing.sm,
            children: [
              for (final s in order) _stageCountChip(s, d.stageCounts[s] ?? 0),
            ],
          ),
        ],
      ),
    );
  }

  Widget _pipelineBar(List<String> order, Map<String, int> counts, int total) {
    if (total == 0) return const SizedBox.shrink();
    return ClipRRect(
      borderRadius: BorderRadius.circular(AppRadius.pill),
      child: SizedBox(
        height: 10,
        child: Row(
          children: [
            for (final stage in order)
              if ((counts[stage] ?? 0) > 0)
                Expanded(
                  flex: counts[stage]!,
                  child: ColoredBox(color: stageColor(stage)),
                ),
          ],
        ),
      ),
    );
  }

  Widget _stageCountChip(String stage, int count) {
    final color = stageColor(stage);
    final ink = stageInk(stage);
    final label = stage.isEmpty
        ? '—'
        : stage[0].toUpperCase() + stage.substring(1);
    return LiquidGlassPill(
      label: label,
      accent: color,
      ink: ink,
      selected: true,
      onTap: () => context.go('/app/pipeline'),
      height: 34,
      horizontalPadding: 12,
      fontSize: 12.5,
      minWidth: stage == 'opportunity' ? 132 : null,
      leading: Text(
        '$count',
        style: TextStyle(
          fontWeight: FontWeight.w800,
          color: context.colors.isDark
              ? Color.lerp(color, Colors.white, 0.55)
              : ink,
          fontSize: 13,
        ),
      ),
    );
  }

  // ── tasks ─────────────────────────────────────────────────────────────────
  Widget _tasksCard(DashboardData d, {bool headerMayWrap = true}) {
    final colors = context.colors;
    final tasks = d.tasks.where((t) => !_doneTaskIds.contains(t.id)).toList();
    final previewTasks = tasks.take(2).toList();
    final remaining = (d.tasksDueToday - _doneTaskIds.length).clamp(0, 1 << 30);
    return _card(
      cardKey: const ValueKey('dashboard-tasks-card'),
      headerMayWrap: headerMayWrap,
      title: 'Tasks due today',
      icon: Icons.task_alt_outlined,
      accent: AppColors.warning,
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(
            child: Text(
              '$remaining',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontWeight: FontWeight.w800,
                color: AppColors.primary,
              ),
            ),
          ),
          const SizedBox(width: AppSpacing.sm),
          _viewAll('/app/tasks', accent: AppColors.warning),
        ],
      ),
      child: tasks.isEmpty
          ? Padding(
              padding: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
              child: Text(
                'Nothing due today.',
                style: TextStyle(color: colors.textSecondary),
              ),
            )
          : Column(children: [for (final t in previewTasks) _taskRow(t)]),
    );
  }

  Widget _taskRow(DashTask t) {
    final colors = context.colors;
    final busy = _busyTaskIds.contains(t.id);
    return _listRow(
      child: Row(
        children: [
          InkWell(
            onTap: busy ? null : () => _completeTask(t),
            borderRadius: BorderRadius.circular(AppRadius.pill),
            child: Padding(
              padding: const EdgeInsets.all(4),
              child: busy
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : Icon(
                      Icons.radio_button_unchecked,
                      size: 18,
                      color: colors.textSecondary,
                    ),
            ),
          ),
          const SizedBox(width: AppSpacing.xs),
          Expanded(child: _taskText(t)),
          if (t.dueAt != null) ...[
            const SizedBox(width: AppSpacing.sm),
            Text(
              _time(t.dueAt!),
              style: TextStyle(color: colors.textSecondary, fontSize: 12),
            ),
          ],
        ],
      ),
    );
  }

  Widget _taskText(DashTask t) {
    final colors = context.colors;
    final hasCustomer = t.customerName != null && t.customerName!.isNotEmpty;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          t.title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: colors.textPrimary,
            fontWeight: FontWeight.w600,
          ),
        ),
        if (hasCustomer)
          Text(
            t.customerName!,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: colors.textSecondary, fontSize: 12),
          ),
      ],
    );
  }

  // ── recent leads ────────────────────────────────────────────────────────────
  Widget _recentCard(DashboardData d, {bool headerMayWrap = true}) {
    final previewLeads = d.recentLeads.take(2).toList();
    return _card(
      cardKey: const ValueKey('dashboard-recent-card'),
      headerMayWrap: headerMayWrap,
      title: 'Recent leads',
      icon: Icons.people_alt_outlined,
      accent: AppColors.tertiary,
      trailing: d.recentLeads.isEmpty
          ? null
          : _viewAll('/app', accent: AppColors.tertiary),
      child: d.recentLeads.isEmpty
          ? _inlineEmpty(
              'No leads yet.',
              'Add your first lead',
              () => context.push('/app/leads/new'),
            )
          : Column(children: [for (final l in previewLeads) _recentRow(l)]),
    );
  }

  Widget _recentRow(DashLead l) {
    return _listRow(
      onTap: () => context.push('/app/leads/${l.id}'),
      child: Row(
        children: [
          Expanded(child: _leadText(l)),
          const SizedBox(width: AppSpacing.sm),
          StageChip(l.stage),
        ],
      ),
    );
  }

  /// A crisp list row inside a card — transparent at rest, a subtle muted fill
  /// + hairline on hover. The neumorphic "glass" row was removed.
  Widget _listRow({required Widget child, VoidCallback? onTap}) {
    final colors = context.colors;
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.xs),
      child: _Hoverable(
        onTap: onTap,
        builder: (hover) => AnimatedContainer(
          duration: AppDuration.hover,
          curve: AppCurve.standard,
          constraints: const BoxConstraints(minHeight: 48),
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.sm,
            vertical: 7,
          ),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(AppRadius.sm),
            color: hover ? colors.surfaceMuted : Colors.transparent,
            border: Border.all(
              color: hover ? colors.border : Colors.transparent,
            ),
          ),
          child: child,
        ),
      ),
    );
  }

  Widget _leadText(DashLead l) {
    final colors = context.colors;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          l.name,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontWeight: FontWeight.w600,
            color: colors.textPrimary,
          ),
        ),
        if (l.createdAt != null)
          Text(
            '${_ago(l.createdAt!)} ago',
            style: TextStyle(color: colors.textSecondary, fontSize: 12),
          ),
      ],
    );
  }

  // ── sources ───────────────────────────────────────────────────────────────
  Widget _sourcesCard(DashboardData d, {bool headerMayWrap = true}) {
    final maxN = d.sourceRoi.fold<int>(1, (a, s) => s.count > a ? s.count : a);
    final previewSources = d.sourceRoi.take(2).toList();
    return _card(
      cardKey: const ValueKey('dashboard-sources-card'),
      headerMayWrap: headerMayWrap,
      title: 'Top sources',
      icon: Icons.insights_outlined,
      accent: AppColors.secondary,
      trailing: Text(
        'last 30 days',
        style: TextStyle(color: context.colors.textSecondary, fontSize: 12),
      ),
      child: d.sourceRoi.isEmpty
          ? Padding(
              padding: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
              child: Text(
                'No source data in the last 30 days.',
                style: TextStyle(color: context.colors.textSecondary),
              ),
            )
          : Column(
              children: [for (final s in previewSources) _sourceRow(s, maxN)],
            ),
    );
  }

  Widget _sourceRow(DashSource s, int maxN) {
    final colors = context.colors;
    final target = maxN == 0 ? 0.0 : s.count / maxN;
    final pct = (target * 100).round();
    final accent = _sourceColor(s.source);
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  _sourceLabel(s.source),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: colors.textPrimary, fontSize: 13),
                ),
              ),
              Text(
                '${s.count} leads · $pct%',
                style: TextStyle(
                  fontWeight: FontWeight.w700,
                  color: colors.textPrimary,
                  fontSize: 12,
                ),
              ),
            ],
          ),
          const SizedBox(height: 5),
          ClipRRect(
            borderRadius: BorderRadius.circular(AppRadius.pill),
            child: SizedBox(
              height: 7,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  ColoredBox(color: colors.surfaceMuted),
                  TweenAnimationBuilder<double>(
                    tween: Tween(begin: 0, end: target),
                    duration: AppDuration.morph,
                    curve: AppCurve.standard,
                    builder: (_, v, _) => FractionallySizedBox(
                      alignment: Alignment.centerLeft,
                      widthFactor: v.clamp(0.0, 1.0),
                      child: ColoredBox(color: accent),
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

  Color _sourceColor(String source) {
    final normalized = source.toLowerCase();
    if (normalized.contains('manual')) return AppColors.tertiary;
    if (normalized.contains('excel') || normalized.contains('import')) {
      return AppColors.secondary;
    }
    if (normalized.contains('whatsapp')) return AppColors.success;
    if (normalized.contains('facebook') || normalized.contains('meta')) {
      return AppColors.accentBlue;
    }
    return AppColors.accentViolet;
  }

  /// Icon colour on a soft accent-tinted tile — the accent itself in light, a
  /// lightened accent in dark (so an indigo/teal icon stays legible on its tint).
  Color _onTint(Color accent, AppPalette colors) =>
      colors.isDark ? Color.lerp(accent, Colors.white, 0.45)! : accent;

  Color _strongInk(Color accent) {
    if (accent == AppColors.warning) return const Color(0xFFB45309);
    if (accent == AppColors.secondary) return const Color(0xFF08796F);
    if (accent == AppColors.tertiary) return const Color(0xFFC2410C);
    if (accent == AppColors.accentViolet) return const Color(0xFF5B21B6);
    if (accent == AppColors.success) return const Color(0xFF047857);
    return accent;
  }

  Widget _inlineEmpty(String message, String cta, VoidCallback onCta) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
      child: Row(
        children: [
          Expanded(
            child: Text(
              message,
              style: TextStyle(color: context.colors.textSecondary),
            ),
          ),
          AppButton(
            label: cta,
            icon: Icons.add_rounded,
            variant: AppButtonVariant.secondary,
            onPressed: onCta,
          ),
        ],
      ),
    );
  }

  // ── helpers ─────────────────────────────────────────────────────────────────
  String _compactCount(int n) {
    if (n >= 1000000) return '${(n / 1000000).toStringAsFixed(1)}m';
    if (n >= 1000) return '${(n / 1000).toStringAsFixed(1)}k';
    return '$n';
  }

  String _sourceLabel(String s) => s.isEmpty
      ? 'Unknown'
      : s
            .replaceAll('_', ' ')
            .replaceFirstMapped(RegExp(r'^\w'), (m) => m[0]!.toUpperCase());

  String _time(DateTime d) {
    final h = d.hour % 12 == 0 ? 12 : d.hour % 12;
    final m = d.minute.toString().padLeft(2, '0');
    return '$h:$m ${d.hour < 12 ? 'AM' : 'PM'}';
  }

  String _ago(DateTime d) {
    final diff = DateTime.now().difference(d);
    if (diff.inMinutes < 1) return 'now';
    if (diff.inHours < 1) return '${diff.inMinutes}m';
    if (diff.inDays < 1) return '${diff.inHours}h';
    if (diff.inDays < 30) return '${diff.inDays}d';
    return '${(diff.inDays / 30).floor()}mo';
  }
}

/// Hover + tap helper — a MouseRegion(click cursor) wrapping a GestureDetector,
/// exposing the hover flag to its [builder]. Used by the KPI cards, stage chips,
/// task rows and recent-lead rows.
/// Day 92 — a dismissible "set up call sync" callout on the dashboard. The OEM Auto-start
/// guide lives at /app/calls; a field agent would otherwise never discover it, so their calls
/// silently stop syncing on aggressive OEMs. Self-gating + self-loading so the dashboard body
/// stays untouched: renders nothing until it confirms a CRM user is on an Android device whose
/// Auto-start still needs enabling and the nudge hasn't been dismissed.
class _CallSyncCallout extends StatefulWidget {
  const _CallSyncCallout();

  @override
  State<_CallSyncCallout> createState() => _CallSyncCalloutState();
}

class _CallSyncCalloutState extends State<_CallSyncCallout> {
  bool _show = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _evaluate());
  }

  Future<void> _evaluate() async {
    if (kIsWeb) return;
    // Read providers defensively — CallLogBridge isn't provided in every context (e.g. a
    // dashboard render test), and a missing provider must NOT throw: just no callout.
    final AppState appState;
    final CallLogBridge bridge;
    try {
      appState = context.read<AppState>();
      bridge = context.read<CallLogBridge>();
    } catch (_) {
      return;
    }
    final user = appState.currentUser;
    if (!bridge.isAndroid || user == null || !user.isCrmUser) return;
    if (await OemSetupTour.isDismissed(user.id)) return;
    // permissionStatus() is bounded by a timeout and can throw (e.g. a wedged platform channel);
    // this callout is best-effort, so treat any failure as "no callout" rather than an unhandled
    // async error (this Future is fire-and-forget from initState).
    final CallLogPermissionStatus status;
    try {
      status = await bridge.permissionStatus();
    } catch (_) {
      return;
    }
    if (!mounted) return;
    if (status.needsOemAutostart) setState(() => _show = true);
  }

  Future<void> _dismiss() async {
    final user = context.read<AppState>().currentUser;
    setState(() => _show = false);
    if (user != null) await OemSetupTour.dismiss(user.id);
  }

  @override
  Widget build(BuildContext context) {
    if (!_show) return const SizedBox.shrink();
    final colors = context.colors;
    return Padding(
      padding: const EdgeInsets.only(top: AppSpacing.lg),
      child: Container(
        padding: const EdgeInsets.all(AppSpacing.md),
        decoration: BoxDecoration(
          color: AppColors.primary.withValues(alpha: 0.06),
          borderRadius: BorderRadius.circular(AppRadius.lg),
          border: Border.all(color: AppColors.primary.withValues(alpha: 0.30)),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Padding(
              padding: EdgeInsets.only(top: 2),
              child: Icon(
                Icons.sync_problem_rounded,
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
                    'Finish call-sync setup',
                    style: TextStyle(
                      color: colors.textPrimary,
                      fontWeight: FontWeight.w800,
                      fontSize: 14,
                    ),
                  ),
                  const SizedBox(height: AppSpacing.xs),
                  Text(
                    'Your phone can stop Anvatrix syncing calls in the background. Turn on '
                    'Auto-start so your calls keep logging automatically.',
                    style: TextStyle(
                      color: colors.textSecondary,
                      fontSize: 12.5,
                      height: 1.35,
                    ),
                  ),
                  const SizedBox(height: AppSpacing.sm),
                  AppButton(
                    label: 'Set up call sync',
                    icon: Icons.tune_rounded,
                    variant: AppButtonVariant.secondary,
                    keepLabelOnMobile: true,
                    onPressed: () =>
                        context.push(withNavSource('/app/calls', 'dashboard')),
                  ),
                ],
              ),
            ),
            IconButton(
              tooltip: 'Dismiss',
              visualDensity: VisualDensity.compact,
              icon: Icon(
                Icons.close_rounded,
                size: 18,
                color: colors.textSecondary,
              ),
              onPressed: _dismiss,
            ),
          ],
        ),
      ),
    );
  }
}

/// Day 93 — admin-facing dashboard nudge: how many agents may have stopped syncing their calls.
/// Self-gating + self-loading (mirrors [_CallSyncCallout]): renders nothing for non-admins, on a
/// missing provider (render tests), on a load error, or when every agent is syncing. Links to the
/// full "Call sync activity" view. Works on web — admins review sync health from the desk.
class _SyncHealthCallout extends StatefulWidget {
  const _SyncHealthCallout();

  @override
  State<_SyncHealthCallout> createState() => _SyncHealthCalloutState();
}

class _SyncHealthCalloutState extends State<_SyncHealthCallout> {
  int _needsAttention = 0;
  int _staleHours = 24;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _evaluate());
  }

  Future<void> _evaluate() async {
    final AppState appState;
    final SyncHealthApi api;
    try {
      appState = context.read<AppState>();
      api = context.read<SyncHealthApi>();
    } catch (_) {
      return; // providers absent (e.g. a render test) — no callout, never throw
    }
    final role = appState.currentUser?.role ?? '';
    if (!const {'super_admin', 'admin', 'manager'}.contains(role)) return;
    try {
      final res = await api.fetch();
      if (!mounted) return;
      setState(() {
        _needsAttention = res.summary.needsAttention;
        _staleHours = res.staleHours;
      });
    } catch (_) {
      // Silent — a missing/erroring sync-health endpoint must not disturb the dashboard.
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_needsAttention <= 0) return const SizedBox.shrink();
    final colors = context.colors;
    final subject = _needsAttention == 1 ? 'agent hasn’t' : 'agents haven’t';
    return Padding(
      padding: const EdgeInsets.only(top: AppSpacing.lg),
      child: Container(
        padding: const EdgeInsets.all(AppSpacing.md),
        decoration: BoxDecoration(
          color: AppColors.warning.withValues(alpha: 0.10),
          borderRadius: BorderRadius.circular(AppRadius.lg),
          border: Border.all(color: AppColors.warning.withValues(alpha: 0.30)),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Padding(
              padding: EdgeInsets.only(top: 2),
              child: Icon(
                Icons.sync_problem_rounded,
                color: AppColors.warning,
                size: 22,
              ),
            ),
            const SizedBox(width: AppSpacing.md),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '$_needsAttention $subject synced in the last ${_staleHours}h',
                    style: TextStyle(
                      color: colors.textPrimary,
                      fontWeight: FontWeight.w800,
                      fontSize: 14,
                    ),
                  ),
                  const SizedBox(height: AppSpacing.xs),
                  Text(
                    'They may be on leave or simply haven’t opened the app — review who needs a '
                    'nudge or help with their phone settings.',
                    style: TextStyle(
                      color: colors.textSecondary,
                      fontSize: 12.5,
                      height: 1.35,
                    ),
                  ),
                  const SizedBox(height: AppSpacing.sm),
                  AppButton(
                    label: 'Review sync activity',
                    icon: Icons.fact_check_outlined,
                    variant: AppButtonVariant.secondary,
                    keepLabelOnMobile: true,
                    onPressed: () => context.push(
                      withNavSource('/app/calls/sync-health', 'dashboard'),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Hoverable extends StatefulWidget {
  const _Hoverable({required this.builder, this.onTap});
  final Widget Function(bool hover) builder;
  final VoidCallback? onTap;

  @override
  State<_Hoverable> createState() => _HoverableState();
}

class _HoverableState extends State<_Hoverable> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final child = widget.builder(_hover);
    return MouseRegion(
      cursor: widget.onTap == null
          ? MouseCursor.defer
          : SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: widget.onTap == null
          ? child
          : GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: widget.onTap,
              child: child,
            ),
    );
  }
}
