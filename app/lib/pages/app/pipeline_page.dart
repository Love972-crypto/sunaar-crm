import 'package:anvatrix_ds/anvatrix_ds.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/auto_refresh.dart';
import '../../core/responsive.dart';
import '../../core/snackbars.dart';
import '../../core/theme.dart';
import '../../models/customer.dart';
import '../../models/pipeline_filters.dart';
import '../../services/customer_api.dart';
import '../../state/loading_controller.dart';
import '../../widgets/app_button.dart';
import '../../widgets/app_error_state.dart';
import '../../widgets/brand_loading_view.dart';
import '../../widgets/filter_bar.dart';
import '../../widgets/lead_conversion_sheet.dart';
import '../../widgets/pipeline_filters_sheet.dart';
import '../../widgets/stage_age_chip.dart';
import '../../widgets/stage_chip.dart';
import 'app_shell.dart';
import '../../widgets/lead_stage_move.dart';
import 'sheets.dart';

// The lifecycle order, the "a step back needs a reason" rule, and the reason dialog now live in
// widgets/lead_stage_move.dart, so this board and the Lead Inbox's row-level stage action share
// one definition instead of two copies drifting apart.

/// The Pipeline board (apptask Day-15 + Day-16): one column per lifecycle stage,
/// each showing its count + the leads in it. Tap a card → detail page; DRAG a
/// card to another column to change its stage (optimistic move, rollback on
/// failure). Works with mouse drag (web) and touch long-press (mobile).
/// The page body's own box, so a test can read the band gutter it was given
/// rather than its position on screen (`D-394`).
const Key pipelineBodyKey = ValueKey<String>('pipeline-body');

class PipelinePage extends StatefulWidget {
  const PipelinePage({super.key});

  @override
  State<PipelinePage> createState() => _PipelinePageState();
}

class _StageDef {
  const _StageDef(this.key, this.label);
  final String key;
  final String label;
}

class _PipelinePageState extends State<PipelinePage>
    with WidgetsBindingObserver, AutoRefreshMixin {
  static const _stages = [
    _StageDef('lead', 'Lead'),
    _StageDef('opportunity', 'Opportunity'),
    _StageDef('customer', 'Customer'),
    _StageDef('won', 'Won'),
    _StageDef('lost', 'Lost'),
  ];

  final Map<String, List<Customer>> _byStage = {};
  final Map<String, int> _totals = {};
  final Map<String, bool> _colError = {}; // per-column load failure
  final Set<String> _moving = {}; // lead ids currently being moved
  bool _loading = true;
  bool _didInit = false;
  PipelineFilters _filters = PipelineFilters.none;

  // MOBILE only: which single stage the phone view is showing. The horizontal
  // board is unusable on a phone, so mobile shows ONE stage at a time picked via
  // the stage selector. Desktop/tablet ignore this entirely. Defaults to the
  // first stage ('lead').
  String _mobileStage = _stages.first.key;

  @override
  void initState() {
    super.initState();
    startAutoRefresh(); // live board: stage moves by other agents show up without a manual refresh
  }

  @override
  void dispose() {
    stopAutoRefresh();
    super.dispose();
  }

  @override
  String? get realtimeResource => 'customers'; // instant push on lead create/edit/stage-move
  @override
  Future<void> onAutoRefresh() async {
    if (_moving.isNotEmpty || _loading) {
      return; // never disrupt a drag-move or first load
    }
    await _load(silent: true);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_didInit) {
      _didInit = true;
      _load();
    }
  }

  Future<void> _load({bool silent = false}) async {
    // Don't reload while a drag-move is mid-flight — overwriting the columns
    // would race the optimistic move (the board is already correct optimistically
    // and a fresh load follows once the move settles).
    if (_moving.isNotEmpty) return;
    // Show the full skeleton only on the FIRST load — on re-entry / retry keep
    // the populated board mounted and swap results in silently (no flash, no jump).
    setState(() {
      if (_byStage.isEmpty) _loading = true;
    });
    final api = context.read<CustomerApi>();

    // Each column loads independently: one failing column never tears down the
    // others. Returns (key, items, total, ok) per stage.
    final results = await Future.wait(
      _stages.map((s) async {
        try {
          final r = await api.listStage(
            s.key,
            assignedTo: _filters.assignedToMe ? 'me' : null,
            createdFrom: _filters.createdFrom,
            createdTo: _filters.createdTo,
            source: _filters.source,
          );
          return (key: s.key, items: r.items, total: r.total, ok: true);
        } catch (_) {
          return (key: s.key, items: const <Customer>[], total: 0, ok: false);
        }
      }),
    );
    if (!mounted) return;
    setState(() {
      for (final r in results) {
        if (r.ok) {
          _colError[r.key] = false;
          _byStage[r.key] = r.items;
          _totals[r.key] = r.total;
        } else if (!silent) {
          // A silent (poll) blip keeps the column's last-good data + leaves its error state
          // untouched, so a transient network hiccup never flashes a column error.
          _colError[r.key] = true;
        }
      }
      _loading = false;
    });
  }

  bool get _allFailed =>
      _byStage.isEmpty && _stages.every((s) => _colError[s.key] == true);

  Future<void> _openLead(String id) async {
    // Refresh the instant an edit/task succeeds (onChanged) — robust to closing
    // the sheet via scrim / back / ESC. changed==true on close is a fallback.
    var refreshed = false;
    void refresh() {
      if (!mounted || refreshed) return;
      refreshed = true;
      _load();
    }

    final changed = await openCustomerSheet(context, id, onChanged: refresh);
    if (changed == true) refresh();
  }

  /// Move [c] from its current stage to [toStage] — optimistic: update the UI
  /// immediately, call the backend, and roll back if it fails. All list edits
  /// are idempotent (remove-before-insert) so a concurrent `_load()` can't leave
  /// a duplicate card or drift the counts; failed moves restore the card to its
  /// original slot.
  Future<void> _moveTo(Customer c, String toStage) async {
    final fromStage = c.lifecycleStage;
    if (fromStage == toStage || _moving.contains(c.id)) return;

    final api = context.read<CustomerApi>();

    // A backward move (or to/from 'lost') needs a reason (backend rule). Ask FIRST,
    // before the optimistic move, so cancelling leaves the board untouched (no jump).
    String? reason;
    if (isBackwardLeadStageMove(fromStage, toStage)) {
      reason = await promptLeadStageReason(
        context,
        from: fromStage,
        to: toStage,
      );
      if (reason == null) return; // user cancelled → don't move
    }

    final fromIdx = _byStage[fromStage]?.indexWhere((x) => x.id == c.id) ?? -1;
    final moved = _withStage(c, toStage);

    // Optimistic: pull from the old column, push onto the new one (idempotent).
    setState(() {
      _moving.add(c.id);
      _byStage[fromStage]?.removeWhere((x) => x.id == c.id);
      final toList = _byStage[toStage] ??= [];
      toList.removeWhere((x) => x.id == c.id);
      toList.insert(0, moved);
      _totals[fromStage] = _dec(_totals[fromStage]);
      _totals[toStage] = (_totals[toStage] ?? 0) + 1;
    });

    try {
      await api.moveStage(c.id, toStage, reason: reason);
      if (!mounted) return;
      setState(() => _moving.remove(c.id));
      AppSnack.success(
        context,
        '${c.name.isEmpty ? 'Lead' : c.name} moved to ${_label(toStage)}.',
        title: 'Moved',
      );
      // Won → ask for the Conversion Details (the bill) now. Optional: closing it keeps the move.
      if (toStage == 'won') {
        await offerLeadConversion(
          context,
          customerId: c.id,
          customerName: c.name.isEmpty ? 'Lead' : c.name,
        );
      }
    } catch (e) {
      if (!mounted) return;
      // Idempotent rollback: drop from BOTH columns first (a _load may have
      // re-added it), then restore to the source column at its original index.
      setState(() {
        _moving.remove(c.id);
        _byStage[toStage]?.removeWhere((x) => x.id == c.id);
        final fromList = _byStage[fromStage] ??= [];
        fromList.removeWhere((x) => x.id == c.id);
        fromList.insert(fromIdx < 0 ? 0 : fromIdx.clamp(0, fromList.length), c);
        _totals[toStage] = _dec(_totals[toStage]);
        _totals[fromStage] = (_totals[fromStage] ?? 0) + 1;
      });
      // Actionable message when the backend specifically needs a reason.
      final code = e is DioException && e.response?.data is Map
          ? (e.response!.data as Map)['error']?.toString()
          : null;
      AppSnack.error(
        context,
        code == 'stage_change_reason_required'
            ? 'A reason is required to move a lead backward or to/from Lost.'
            : 'Could not move the lead. Please try again.',
      );
    }
  }

  /// Ask for the mandatory reason on a backward / to-or-from-Lost move. Returns the
  /// trimmed reason, or null if the user cancelled (then the move is aborted).

  static int _dec(int? v) => ((v ?? 1) - 1) < 0 ? 0 : (v ?? 1) - 1;

  static Customer _withStage(Customer c, String stage) => Customer(
    id: c.id,
    name: c.name,
    phone: c.phone,
    email: c.email,
    lifecycleStage: stage,
    temperature: c.temperature,
    city: c.city,
    tags: c.tags,
    score: c.score,
    nextFollowUpAt: c.nextFollowUpAt,
    lastContactedAt: c.lastContactedAt,
    createdAt: c.createdAt,
    // A stage move resets the dwell clock (backend sets stage_entered_at=now()),
    // so the optimistic card reads "Today" until the next load confirms it.
    stageEnteredAt: DateTime.now(),
    notes: c.notes,
  );

  static String _label(String key) => _stages
      .firstWhere((s) => s.key == key, orElse: () => _stages.first)
      .label;

  @override
  Widget build(BuildContext context) {
    return AppShell(
      activeNav: 'pipeline',
      floatingActionButton: context.isCompact ? _filterFab() : null,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _header(),
          Expanded(child: _body()),
        ],
      ),
    );
  }

  String get _band => anvBandFor(MediaQuery.sizeOf(context).width).name;

  /// `54:173` pads 28, `63:2688` pads 20 and `63:631` pads 16. The board used
  /// the app-wide header padding above a flat 24 below (`D-394`).
  double get _gutterX => switch (_band) {
    'mobile' => AnvComponentGeometry.pipelinePadXMobile,
    'tablet' => AnvComponentGeometry.pipelinePadXTablet,
    _ => AnvComponentGeometry.pipelinePadXDesktop,
  };

  double get _padY => _band == 'mobile'
      ? AnvComponentGeometry.pipelinePadYMobile
      : AnvComponentGeometry.pipelinePadYDesktop;

  double get _bodyGap => _band == 'mobile'
      ? AnvComponentGeometry.pipelineBodyGapMobile
      : AnvComponentGeometry.pipelineBodyGap;

  /// `63:2688` reserves 96 below the board for the filter FAB; the desktop
  /// body has no FAB and pays its ordinary 24.
  double get _padBottom =>
      _band == 'tablet' ? AnvComponentGeometry.pipelineFabReserveTablet : _padY;

  Widget _header() {
    return Padding(
      padding: EdgeInsets.fromLTRB(_gutterX, _padY, _gutterX, _bodyGap),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Pipeline',
                  style: TextStyle(
                    fontSize: context.pageTitleSize,
                    fontWeight: FontWeight.w800,
                    color: context.colors.textPrimary,
                  ),
                ),
                if (context.showHeaderSubtitle) ...[
                  const SizedBox(height: 2),
                  Text(
                    'Your leads across every stage.',
                    style: TextStyle(color: context.colors.textSecondary),
                  ),
                ],
              ],
            ),
          ),
          if (!context.isCompact) ...[
            const SizedBox(width: AppSpacing.md),
            _filterButton(),
          ],
        ],
      ),
    );
  }

  Widget _filterFab() {
    return Builder(
      builder: (fabContext) => FilterFab.custom(
        heroTag: 'pipeline-filters',
        onPressed: () => _openFilters(fabContext),
        activeCount: _filters.activeCount,
      ),
    );
  }

  Widget _filterButton() {
    final active = _filters.isActive;
    // Builder so the popover anchors to the BUTTON's context (opens right under it,
    // not detached at the screen bottom).
    return Builder(
      builder: (btnContext) => AppButton(
        label: active ? 'Filters · ${_filters.activeCount}' : 'Filters',
        icon: Icons.tune_rounded,
        variant: AppButtonVariant.secondary,
        // When filters are active, keep the "· N" count visible on mobile too;
        // when none, collapse to the compact tune icon.
        keepLabelOnMobile: active,
        onPressed: () => _openFilters(btnContext),
      ),
    );
  }

  void _openFilters(BuildContext anchorContext) {
    showPipelineFilters(
      anchorContext,
      initial: _filters,
      onApply: (f) async {
        if (!mounted) return;
        setState(() => _filters = f);
        // Branded overlay while the board reloads with the new filters.
        await context.runLoading(() => _load());
      },
    );
  }

  Widget _body() {
    if (_loading) return _skeleton();
    if (_allFailed) {
      return _errorState('Could not load the pipeline. Please try again.');
    }

    // MOBILE: the horizontal multi-column board is unusable on a phone, so show
    // ONE stage at a time with a stage selector on top. Desktop/tablet keep the
    // full board (below) byte-for-byte.
    if (context.isMobile) return _mobileBody();

    // Horizontal board of columns; each column scrolls vertically.
    // Clip.none so the soft card/column shadows aren't sheared at the viewport edge.
    return Padding(
      key: pipelineBodyKey,
      // The header above already spent the body's top pad.
      padding: EdgeInsets.fromLTRB(_gutterX, 0, _gutterX, _padBottom),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        clipBehavior: Clip.none,
        child: Row(
          crossAxisAlignment:
              CrossAxisAlignment.stretch, // equal-height columns
          children: [
            for (final s in _stages) ...[
              _column(s),
              // `54:183` and `63:2696` both space their columns 16 apart.
              const SizedBox(width: AnvComponentGeometry.pipelineColumnGap),
            ],
          ],
        ),
      ),
    );
  }

  // ── MOBILE: one stage at a time ───────────────────────────────────────────
  // A phone can't usefully show 5 side-by-side columns, so instead we render a
  // horizontal scrollable row of stage chips (name + count) and, below it, a
  // single vertical list of that one stage's lead cards. Each card carries a
  // "move to stage" menu that reuses the exact same _moveTo() as desktop drag.

  Widget _mobileBody() {
    // If a stale _mobileStage somehow isn't a known key, fall back to the first.
    final selected = _stages.any((s) => s.key == _mobileStage)
        ? _mobileStage
        : _stages.first.key;
    final items = _byStage[selected] ?? const <Customer>[];
    final total = _totals[selected] ?? 0;
    final failed = _colError[selected] == true;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _mobileStageSelector(selected),
        SizedBox(height: _bodyGap),
        Expanded(
          child: Padding(
            key: pipelineBodyKey,
            // `63:631` pads 16 with 14 top and bottom, and stacks its deals 8
            // apart — where this used to be a flat 12 on every edge.
            padding: EdgeInsets.fromLTRB(_gutterX, 0, _gutterX, _padY),
            child: AnimatedSwitcher(
              duration: AppDuration.menuOpen,
              switchInCurve: AppCurve.standard,
              switchOutCurve: AppCurve.standard,
              child: _mobileStageList(
                key: ValueKey('mobile-stage-$selected'),
                stageKey: selected,
                items: items,
                total: total,
                failed: failed,
              ),
            ),
          ),
        ),
      ],
    );
  }

  /// Horizontal scrollable row of stage chips. The selected stage is filled with
  /// its brand colour; each chip shows the stage label + its lead count.
  Widget _mobileStageSelector(String selected) {
    final colors = context.colors;
    return SizedBox(
      height: 40,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
        itemCount: _stages.length,
        separatorBuilder: (_, _) => const SizedBox(width: AppSpacing.sm),
        itemBuilder: (context, i) {
          final s = _stages[i];
          final color = stageColor(s.key);
          final count = _totals[s.key] ?? 0;
          final isSel = s.key == selected;
          final countInk = isSel
              ? Colors.white
              : (colors.isDark
                    ? Color.lerp(color, Colors.white, 0.55)!
                    : stageInk(s.key));
          return Material(
            color: Colors.transparent,
            child: InkWell(
              borderRadius: BorderRadius.circular(AppRadius.pill),
              onTap: isSel ? null : () => setState(() => _mobileStage = s.key),
              child: AnimatedContainer(
                duration: AppDuration.hover,
                curve: AppCurve.standard,
                padding: const EdgeInsets.symmetric(
                  horizontal: AppSpacing.md,
                  vertical: AppSpacing.sm,
                ),
                decoration: BoxDecoration(
                  color: isSel
                      ? color
                      : colors.surface.withValues(
                          alpha: colors.isDark ? 0.40 : 0.55,
                        ),
                  borderRadius: BorderRadius.circular(AppRadius.pill),
                  border: Border.all(color: isSel ? color : colors.border),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 8,
                      height: 8,
                      decoration: BoxDecoration(
                        color: isSel ? Colors.white : color,
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: AppSpacing.sm),
                    Text(
                      s.label,
                      style: TextStyle(
                        color: isSel ? Colors.white : colors.textPrimary,
                        fontWeight: FontWeight.w700,
                        fontSize: 13,
                      ),
                    ),
                    const SizedBox(width: 6),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 1,
                      ),
                      decoration: BoxDecoration(
                        color: isSel
                            ? Colors.white.withValues(alpha: 0.22)
                            : color.withValues(
                                alpha: colors.isDark ? 0.20 : 0.12,
                              ),
                        borderRadius: BorderRadius.circular(AppRadius.pill),
                      ),
                      child: Text(
                        '$count',
                        style: TextStyle(
                          color: countInk,
                          fontWeight: FontWeight.w700,
                          fontSize: 11.5,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  /// The single vertical list of the selected stage's cards on mobile. Reuses the
  /// exact desktop _card() and shares the failed/empty states with the board.
  Widget _mobileStageList({
    required Key key,
    required String stageKey,
    required List<Customer> items,
    required int total,
    required bool failed,
  }) {
    final colors = context.colors;
    if (failed) {
      return KeyedSubtree(
        key: key,
        child: _failedColumn(_stages.firstWhere((s) => s.key == stageKey)),
      );
    }
    if (items.isEmpty) {
      return KeyedSubtree(key: key, child: _emptyColumn(false));
    }
    return ListView.separated(
      key: key,
      padding: EdgeInsets.zero,
      itemCount: items.length + (total > items.length ? 1 : 0),
      separatorBuilder: (_, _) => const SizedBox(height: AppSpacing.sm),
      itemBuilder: (context, i) {
        if (i >= items.length) {
          // "Showing N of M" footer when the stage is capped (mirrors desktop).
          return Padding(
            padding: const EdgeInsets.only(top: AppSpacing.xs),
            child: Text(
              'Showing ${items.length} of $total',
              textAlign: TextAlign.center,
              style: TextStyle(color: colors.textSecondary, fontSize: 12),
            ),
          );
        }
        return _mobileCard(items[i]);
      },
    );
  }

  /// A mobile lead card: the exact desktop _card() plus a trailing "move to
  /// stage" menu (drag-between-columns isn't available with one column visible).
  /// The menu calls the SAME _moveTo() as desktop, so all move semantics —
  /// optimistic update, backward-move reason prompt, rollback — are identical.
  Widget _mobileCard(Customer c) {
    if (_moving.contains(c.id)) {
      return Opacity(opacity: 0.5, child: _card(c));
    }
    return Stack(
      children: [
        _card(c),
        Positioned(top: 2, right: 2, child: _mobileMoveMenu(c)),
      ],
    );
  }

  Widget _mobileMoveMenu(Customer c) {
    final colors = context.colors;
    return PopupMenuButton<String>(
      tooltip: 'Move to stage',
      padding: EdgeInsets.zero,
      icon: Icon(
        Icons.swap_horiz_rounded,
        size: 20,
        color: colors.textSecondary,
      ),
      color: colors.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadius.md),
      ),
      onSelected: (toStage) => _moveTo(c, toStage),
      itemBuilder: (context) => [
        for (final s in _stages)
          if (s.key != c.lifecycleStage)
            PopupMenuItem<String>(
              value: s.key,
              child: Row(
                children: [
                  Container(
                    width: 9,
                    height: 9,
                    decoration: BoxDecoration(
                      color: stageColor(s.key),
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: AppSpacing.sm),
                  Expanded(
                    child: Text(
                      'Move to ${s.label}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: colors.textPrimary),
                    ),
                  ),
                ],
              ),
            ),
      ],
    );
  }

  Widget _column(_StageDef s) {
    final items = _byStage[s.key] ?? const <Customer>[];
    final total = _totals[s.key] ?? 0;
    final failed = _colError[s.key] == true;
    final color = stageColor(s.key);
    final colors = context.colors;
    final countInk = colors.isDark
        ? Color.lerp(color, Colors.white, 0.55)!
        : stageInk(s.key);

    return SizedBox(
      // `54:184` and its tablet twin are both 300 — the board scrolls at 834
      // rather than the columns narrowing (`300:13636`).
      width: AnvComponentGeometry.pipelineColumnWidth,
      // Equal-height columns (kanban): the column fills the board height and the
      // card area scrolls INSIDE it — so a 1-card column is the SAME height as an
      // empty one (no short/tall unevenness). The bounded board height also means
      // the Expanded card area can never overflow on a short window.
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Column header: colour dot + label + count pill.
          Container(
            padding: const EdgeInsets.symmetric(
              horizontal: AppSpacing.md,
              vertical: AppSpacing.md,
            ),
            decoration: BoxDecoration(
              color: colors.surface,
              borderRadius: BorderRadius.circular(AppRadius.md),
              border: Border.all(color: colors.border),
              boxShadow: colors.isDark ? null : AppShadow.sm,
            ),
            child: Row(
              children: [
                Container(
                  width: 9,
                  height: 9,
                  decoration: BoxDecoration(
                    color: color,
                    shape: BoxShape.circle,
                  ),
                ),
                const SizedBox(width: AppSpacing.sm),
                Text(
                  s.label,
                  style: TextStyle(
                    color: colors.textPrimary,
                    fontWeight: FontWeight.w700,
                    fontSize: 15,
                  ),
                ),
                const Spacer(),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: color.withValues(alpha: colors.isDark ? 0.20 : 0.12),
                    borderRadius: BorderRadius.circular(AppRadius.pill),
                  ),
                  child: Text(
                    '$total',
                    style: TextStyle(
                      color: countInk,
                      fontWeight: FontWeight.w700,
                      fontSize: 12.5,
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: AppSpacing.md),
          // Drop zone FILLS the rest of the column (so all columns are equal height)
          // and scrolls its cards internally.
          Expanded(
            child: DragTarget<Customer>(
              // Reject same-stage drops AND drops onto a column that failed to
              // load (its optimistic card would be invisible behind the error).
              onWillAcceptWithDetails: (d) =>
                  d.data.lifecycleStage != s.key && _colError[s.key] != true,
              onAcceptWithDetails: (d) => _moveTo(d.data, s.key),
              builder: (context, candidate, rejected) {
                final hovering = candidate.isNotEmpty;
                return AnimatedContainer(
                  duration: AppDuration.hover,
                  curve: AppCurve.standard,
                  padding: const EdgeInsets.all(AppSpacing.sm),
                  decoration: BoxDecoration(
                    // A subtle full-height "lane" shown for EVERY column (filled or
                    // empty) so they all read as uniform; the stage colour tints it
                    // on drag-over.
                    color: hovering
                        ? color.withValues(alpha: colors.isDark ? 0.14 : 0.07)
                        : colors.surface.withValues(
                            alpha: colors.isDark ? 0.40 : 0.45,
                          ),
                    borderRadius: BorderRadius.circular(AppRadius.lg),
                    border: Border.all(
                      color: hovering
                          ? color.withValues(alpha: 0.5)
                          : colors.border,
                      width: hovering ? 1.5 : 1,
                    ),
                  ),
                  child: failed
                      ? _failedColumn(s)
                      : items.isEmpty
                      ? _emptyColumn(hovering)
                      : ListView.separated(
                          padding: EdgeInsets.zero,
                          itemCount: items.length,
                          separatorBuilder: (_, _) =>
                              const SizedBox(height: AppSpacing.sm),
                          itemBuilder: (context, i) => _draggableCard(items[i]),
                        ),
                );
              },
            ),
          ),
          // "Showing N of M" affordance when the column is capped.
          if (!failed && total > items.length) ...[
            const SizedBox(height: AppSpacing.sm),
            Text(
              'Showing ${items.length} of $total',
              textAlign: TextAlign.center,
              style: TextStyle(color: colors.textSecondary, fontSize: 12),
            ),
          ],
        ],
      ),
    );
  }

  Widget _failedColumn(_StageDef s) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.cloud_off_rounded, size: 28, color: AppColors.error),
          const SizedBox(height: AppSpacing.sm),
          Text(
            "Couldn't load",
            style: TextStyle(color: context.colors.textSecondary, fontSize: 13),
          ),
          const SizedBox(height: AppSpacing.sm),
          AppButton(
            label: 'Retry',
            icon: Icons.refresh_rounded,
            variant: AppButtonVariant.tertiary,
            onPressed: _load,
            keepLabelOnMobile: true,
          ),
        ],
      ),
    );
  }

  Widget _emptyColumn(bool hovering) {
    final filtered = _filters.isActive;
    final colors = context.colors;
    return Center(
      child: hovering
          ? const Text(
              'Drop to move here',
              textAlign: TextAlign.center,
              style: TextStyle(
                color: AppColors.primary,
                fontSize: 13,
                fontWeight: FontWeight.w600,
              ),
            )
          // scaleDown so the empty-state never overflows a very short column
          // (e.g. a 420px-tall window) — it shrinks to fit instead of striping.
          : FittedBox(
              fit: BoxFit.scaleDown,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    filtered
                        ? Icons.filter_alt_off_outlined
                        : Icons.inbox_outlined,
                    size: 22,
                    color: colors.textTertiary,
                  ),
                  const SizedBox(height: AppSpacing.sm),
                  Text(
                    filtered
                        ? 'No leads match your filters'
                        : 'No leads in this stage yet',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: colors.textSecondary,
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    filtered
                        ? 'Try clearing a filter.'
                        : 'Drag a card here to move it.',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: colors.textTertiary, fontSize: 12),
                  ),
                ],
              ),
            ),
    );
  }

  /// Wraps a card in a Draggable (mouse drag on web, long-press drag on touch).
  /// The dragged feedback is a slightly-elevated copy; the source dims while
  /// dragging. A card mid-move (awaiting the server) isn't draggable.
  Widget _draggableCard(Customer c) {
    final card = _card(c);
    if (_moving.contains(c.id)) {
      return KeyedSubtree(
        key: ValueKey('lead-${c.id}'),
        child: Opacity(opacity: 0.5, child: card),
      );
    }
    final feedback = Material(
      color: Colors.transparent,
      child: SizedBox(
        width: 296,
        child: Transform.rotate(
          angle: 0.02,
          child: DecoratedBox(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(AppRadius.md),
              boxShadow: AppShadow.cardHover,
            ),
            child: _card(c),
          ),
        ),
      ),
    );
    return LongPressDraggable<Customer>(
      key: ValueKey('lead-${c.id}'),
      data: c,
      delay: const Duration(milliseconds: 120),
      feedback: feedback,
      childWhenDragging: Opacity(opacity: 0.35, child: card),
      child: card,
    );
  }

  Widget _card(Customer c) {
    final colors = context.colors;
    final subtitle = <String>[
      if (c.phone != null && c.phone!.isNotEmpty) c.phone!,
      if (c.city != null && c.city!.isNotEmpty) c.city!,
    ].join('  •  ');

    return Material(
      color: colors.surface,
      borderRadius: BorderRadius.circular(AppRadius.md),
      child: InkWell(
        onTap: () => _openLead(c.id),
        borderRadius: BorderRadius.circular(AppRadius.md),
        child: Container(
          padding: const EdgeInsets.all(AppSpacing.md),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(AppRadius.md),
            border: Border.all(color: colors.border),
            boxShadow: colors.isDark
                ? const [
                    BoxShadow(
                      color: Color(0x33000000),
                      blurRadius: 10,
                      offset: Offset(0, 4),
                      spreadRadius: -6,
                    ),
                  ]
                : AppShadow.sm,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      c.name.isEmpty ? 'Unnamed lead' : c.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: colors.textPrimary,
                        fontWeight: FontWeight.w700,
                        fontSize: 14,
                      ),
                    ),
                  ),
                  if (c.hasScore) ...[
                    const SizedBox(width: AppSpacing.sm),
                    _scoreChip(c.score!),
                  ],
                ],
              ),
              if (subtitle.isNotEmpty) ...[
                const SizedBox(height: 3),
                Text(
                  subtitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: colors.textSecondary, fontSize: 12.5),
                ),
              ],
              // Stage-aging chip (Day-19): days dwelled in the current stage, colour
              // green/amber/red. Hidden until stage_entered_at lands (gates the gap).
              if (c.stageEnteredAt != null) ...[
                const SizedBox(height: 8),
                StageAgeChip(c.stageEnteredAt),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _scoreChip(int score) {
    final colors = context.colors;
    final ink = colors.isDark
        ? Color.lerp(AppColors.secondary, Colors.white, 0.55)!
        : AppColors.secondaryInk;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(
        color: AppColors.secondary.withValues(
          alpha: colors.isDark ? 0.20 : 0.14,
        ),
        borderRadius: BorderRadius.circular(AppRadius.pill),
        border: Border.all(
          color: AppColors.secondary.withValues(
            alpha: colors.isDark ? 0.42 : 0.30,
          ),
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.auto_awesome, size: 11, color: ink),
          const SizedBox(width: 3),
          Text(
            '$score',
            style: TextStyle(
              color: ink,
              fontWeight: FontWeight.w700,
              fontSize: 11.5,
            ),
          ),
        ],
      ),
    );
  }

  Widget _errorState(String message) {
    return AppErrorState(message: message, onRetry: _load);
  }

  // Branded loader (not grey column skeletons) while the board loads.
  Widget _skeleton() => const BrandLoadingView();
}
