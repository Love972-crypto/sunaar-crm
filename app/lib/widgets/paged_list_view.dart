import 'package:flutter/material.dart';

import '../core/theme.dart';
import 'app_button.dart';
import 'brand_loading_view.dart';
import 'empty_state.dart';

/// One page of results from a server list endpoint.
class PagedResult<T> {
  const PagedResult(this.items, this.total);
  final List<T> items;

  /// Windowed total (what the server reports as the full count for this query),
  /// so the list knows when it has loaded everything (`items.length >= total`).
  final int total;
}

/// Fetches page [page] (1-based) of size [limit].
typedef PagedFetcher<T> = Future<PagedResult<T>> Function(int page, int limit);
typedef PagedErrorBuilder =
    Widget Function(BuildContext context, Object error, VoidCallback retry);

/// Imperative handle to refresh a [PagedListView] from the outside — e.g. after
/// an add/edit/delete. Attach one and call `controller.refresh()`.
class PagedListController extends ChangeNotifier {
  bool _silentRequested = false;

  void refresh() => notifyListeners();

  /// Background refresh (SSE tick / poll): re-fetches page 1 and merges it over
  /// the already-loaded set — no loader flash, loaded pages kept, scroll
  /// undisturbed. Skipped while a fetch is already in flight.
  void refreshSilently() {
    _silentRequested = true;
    notifyListeners();
  }
}

/// A reusable, infinite-scroll list that loads results [pageSize] at a time
/// (default 50) and appends as the user nears the bottom. This standardises the
/// pagination pattern that was hand-rolled per page (Lead inbox, Branches, …):
/// a 400px look-ahead trigger, a stale-response guard, a bottom loader, a tap-to-
/// retry footer on a failed page, and the mandatory loading/empty/error states.
///
/// Reset-on-filter-change is automatic: pass a [refreshKey] built from the active
/// search + filters (e.g. `'$search|$branch|$stage'`); when it changes the list
/// jumps back to page 1. For a manual refresh (after a mutation) attach a
/// [controller] and call `refresh()`.
class PagedListView<T> extends StatefulWidget {
  const PagedListView({
    super.key,
    required this.fetch,
    required this.itemBuilder,
    required this.emptyBuilder,
    this.refreshKey,
    this.controller,
    this.pageSize = 50,
    this.padding,
    this.separatorHeight = AppSpacing.md,
    this.scrollController,
    this.onTotalChanged,
    this.onItemsChanged,
    this.header,
    this.preserveHeaderInInitialStates = false,
    this.errorBuilder,
    this.columnCount = 1,
    this.crossAxisSpacing = AppSpacing.md,
    this.itemKey,
  }) : assert(columnCount > 0);

  final PagedFetcher<T> fetch;
  final Widget Function(BuildContext context, T item, int index) itemBuilder;

  /// Shown when the FIRST page comes back empty (no items, no error).
  final WidgetBuilder emptyBuilder;

  /// Change this (from the active search/filters) to reset to page 1.
  final Object? refreshKey;

  final PagedListController? controller;
  final int pageSize;
  final EdgeInsetsGeometry? padding;
  final double separatorHeight;

  /// Optional external controller (e.g. to share with a parent). If null, an
  /// internal one is created.
  final ScrollController? scrollController;

  /// Notified with the server `total` after each (re)load — handy for a header
  /// count pill.
  final ValueChanged<int>? onTotalChanged;

  /// Notified with the CURRENTLY-LOADED items (an unmodifiable view) after each
  /// (re)load or append — for a parent that needs the rendered set, e.g. a
  /// "select all on this page" affordance. Fires on reset (page 1) and on each
  /// appended page. Optional + additive; most callers leave it null.
  final ValueChanged<List<T>>? onItemsChanged;

  /// Optional content that scrolls with the first page (workflow guide, page
  /// controls, consent panel). This keeps one vertical scroll owner instead of
  /// nesting a list below a separately scrolling header.
  final Widget? header;

  /// Keeps [header] mounted above the first-page loader/error. Operational
  /// pages use this to avoid a title/filter layout jump while preserving one
  /// scroll owner. Defaults off for backwards compatibility.
  final bool preserveHeaderInInitialStates;

  /// Optional actionable first-page error renderer. The original exception is
  /// retained so callers can map API codes without collapsing permission,
  /// migration, and network failures into one generic empty state.
  final PagedErrorBuilder? errorBuilder;

  /// Groups consecutive loaded items into equal-width columns while retaining
  /// one lazy vertical scroll owner and variable row height. Operational card
  /// registries can use two columns on wide screens without a fixed-height grid.
  final int columnCount;
  final double crossAxisSpacing;

  /// Stable identity for an item (e.g. its server id). Enables de-duplication
  /// when a live-reordered source repeats rows across pages, and the in-place
  /// merge behind [PagedListController.refreshSilently].
  final Object Function(T item)? itemKey;

  @override
  State<PagedListView<T>> createState() => _PagedListViewState<T>();
}

class _PagedListViewState<T> extends State<PagedListView<T>> {
  final List<T> _items = [];
  late final ScrollController _scroll =
      widget.scrollController ?? ScrollController();
  final bool _ownsScroll = false;

  int _page = 1;
  int _total = 0;
  bool _loading = true; // first-page load
  bool _loadingMore = false;
  bool _loadMoreFailed = false;
  Object? _error; // first-page error
  int _reqSeq = 0;

  bool get _hasMore => _items.length < _total;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_onScroll);
    widget.controller?.addListener(_onControllerRefresh);
    _fetch(reset: true);
  }

  @override
  void didUpdateWidget(covariant PagedListView<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller?.removeListener(_onControllerRefresh);
      widget.controller?.addListener(_onControllerRefresh);
    }
    if (oldWidget.refreshKey != widget.refreshKey) {
      _fetch(reset: true);
    }
  }

  @override
  void dispose() {
    _scroll.removeListener(_onScroll);
    if (_ownsScroll || widget.scrollController == null) _scroll.dispose();
    widget.controller?.removeListener(_onControllerRefresh);
    super.dispose();
  }

  void _onControllerRefresh() {
    final silent = widget.controller?._silentRequested == true;
    widget.controller?._silentRequested = false;
    if (silent && (_loading || _loadingMore)) return;
    _fetch(reset: true, silent: silent);
  }

  // Surface the loaded items to a parent AFTER the current frame, so a parent
  // setState (e.g. recomputing a select-all checkbox) never fires mid-build.
  void _notifyItems() {
    final cb = widget.onItemsChanged;
    if (cb == null) return;
    final snapshot = List<T>.unmodifiable(_items);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) cb(snapshot);
    });
  }

  void _onScroll() {
    if (!_scroll.hasClients) return;
    final pos = _scroll.position;
    if (pos.pixels >= pos.maxScrollExtent - 400 &&
        _hasMore &&
        !_loadingMore &&
        !_loadMoreFailed &&
        _error == null) {
      _fetch();
    }
  }

  Future<void> _fetch({bool reset = false, bool silent = false}) async {
    final reqId = ++_reqSeq;
    // A silent reset merges fresh page 1 over the loaded set instead of
    // clearing it (refresh never blanks painted content; no UI jump), so a
    // background tick can't truncate a scrolled list.
    final mergeSilently = reset && silent && _items.isNotEmpty;
    if (reset) {
      if (mergeSilently) {
        setState(() => _loadMoreFailed = false);
      } else {
        setState(() {
          _loading = true;
          _error = null;
          _loadMoreFailed = false;
          _page = 1;
        });
      }
    } else {
      setState(() => _loadingMore = true);
    }
    try {
      final page = reset ? 1 : _page + 1;
      final res = await widget.fetch(page, widget.pageSize);
      if (!mounted || reqId != _reqSeq) return;
      setState(() {
        final key = widget.itemKey;
        var stalled = false;
        if (mergeSilently && key != null) {
          // Fresh page 1 owns the top; every retained row it doesn't contain
          // is older than its last row under activity ordering, so the tail
          // stays correctly ordered and _page keeps its loaded depth.
          final incoming = res.items.map(key).toSet();
          final tail = _items
              .where((item) => !incoming.contains(key(item)))
              .toList();
          _items
            ..clear()
            ..addAll(res.items)
            ..addAll(tail);
        } else if (reset) {
          _items
            ..clear()
            ..addAll(res.items);
          _page = 1;
        } else {
          var appended = res.items;
          if (key != null) {
            final loaded = _items.map(key).toSet();
            appended = res.items
                .where((item) => !loaded.contains(key(item)))
                .toList();
          }
          _items.addAll(appended);
          _page = page;
          stalled = appended.isEmpty;
        }
        // A live-reordered source can hand back an empty or duplicate-only
        // tail page; stop asking for more until a refresh recomputes totals.
        _total = stalled ? _items.length : res.total;
        _error = null;
        _loading = false;
        _loadingMore = false;
        _loadMoreFailed = false;
      });
      widget.onTotalChanged?.call(_total);
      _notifyItems();
    } catch (error) {
      if (!mounted || reqId != _reqSeq) return;
      setState(() {
        _loading = false;
        _loadingMore = false;
        if (mergeSilently) {
          // Keep painted content; the next tick or manual refresh retries.
        } else if (reset) {
          _error = error;
        } else {
          _loadMoreFailed = true; // keep the list; show a retry footer
        }
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_loading && _items.isEmpty) {
      if (!widget.preserveHeaderInInitialStates || widget.header == null) {
        return const BrandLoadingView();
      }
      return ListView(
        controller: _scroll,
        physics: const AlwaysScrollableScrollPhysics(),
        padding: widget.padding,
        children: [
          widget.header!,
          const SizedBox(height: AppSpacing.xl),
          const BrandLoadingView(),
        ],
      );
    }
    if (_error != null && _items.isEmpty) {
      void retry() => _fetch(reset: true);
      final error =
          widget.errorBuilder?.call(context, _error!, retry) ??
          EmptyState(
            icon: Icons.cloud_off_rounded,
            title: 'Something went wrong',
            message: 'Could not load. Pull to refresh or retry.',
            actionLabel: 'Retry',
            onAction: retry,
          );
      if (!widget.preserveHeaderInInitialStates || widget.header == null) {
        return Center(child: error);
      }
      return RefreshIndicator(
        onRefresh: () => _fetch(reset: true),
        child: ListView(
          controller: _scroll,
          physics: const AlwaysScrollableScrollPhysics(),
          padding: widget.padding,
          children: [
            widget.header!,
            const SizedBox(height: AppSpacing.xl),
            error,
          ],
        ),
      );
    }
    if (_items.isEmpty) {
      return RefreshIndicator(
        onRefresh: () => _fetch(reset: true),
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: widget.padding,
          // A 80px SPACER above the natural-height empty state — never a fixed
          // 80px box around it (a tight box makes every EmptyState overflow on
          // small screens; zero-pixel-overflow).
          children: [
            if (widget.header != null) widget.header!,
            const SizedBox(height: 80),
            widget.emptyBuilder(context),
          ],
        ),
      );
    }

    final headerOffset = widget.header == null ? 0 : 1;
    final footerCount = (_hasMore || _loadMoreFailed) ? 1 : 0;
    final itemRowCount =
        (_items.length + widget.columnCount - 1) ~/ widget.columnCount;
    return RefreshIndicator(
      onRefresh: () => _fetch(reset: true),
      child: ListView.separated(
        controller: _scroll,
        padding:
            widget.padding ??
            const EdgeInsets.fromLTRB(
              AppSpacing.lg,
              0,
              AppSpacing.lg,
              AppSpacing.lg,
            ),
        // +1 for the footer (loader / retry / end-of-list) when there's more or
        // a failed page to retry.
        itemCount: headerOffset + itemRowCount + footerCount,
        separatorBuilder: (_, _) => SizedBox(height: widget.separatorHeight),
        itemBuilder: (context, i) {
          if (widget.header != null && i == 0) return widget.header!;
          final rowIndex = i - headerOffset;
          if (rowIndex >= itemRowCount) return _footer();
          final firstItemIndex = rowIndex * widget.columnCount;
          if (widget.columnCount == 1) {
            return widget.itemBuilder(
              context,
              _items[firstItemIndex],
              firstItemIndex,
            );
          }
          return Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (var column = 0; column < widget.columnCount; column++) ...[
                if (column > 0) SizedBox(width: widget.crossAxisSpacing),
                Expanded(
                  child: firstItemIndex + column < _items.length
                      ? widget.itemBuilder(
                          context,
                          _items[firstItemIndex + column],
                          firstItemIndex + column,
                        )
                      : const SizedBox.shrink(),
                ),
              ],
            ],
          );
        },
      ),
    );
  }

  Widget _footer() {
    if (_loadMoreFailed) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: AppSpacing.md),
        child: Center(
          child: AppButton(
            label: 'Retry',
            icon: Icons.refresh_rounded,
            variant: AppButtonVariant.secondary,
            keepLabelOnMobile: true,
            onPressed: () {
              setState(() => _loadMoreFailed = false);
              _fetch();
            },
          ),
        ),
      );
    }
    return const Padding(
      padding: EdgeInsets.symmetric(vertical: AppSpacing.lg),
      child: Center(child: BrandLoadingView(size: 28)),
    );
  }
}
