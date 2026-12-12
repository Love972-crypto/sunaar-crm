import 'package:anvatrix_ds/anvatrix_ds.dart';
import 'package:flutter/material.dart';

import 'anv_notice.dart';
import 'anv_state_block.dart';
import 'paged_list_view.dart';

/// The adopted desktop list shell — a server-paged table on a card, with an
/// attached control band and a pagination footer.
///
/// ## Where its geometry comes from (`D-374`)
///
/// Figma file `bIRI07j8SI8A8AOzCxHGfg`, the approved W2 list frames:
/// **Departments** `60:656` (card `600:20275`, header `600:20289`, row
/// `600:20305`, hover row `600:20325`, footer `600:20427`), with
/// **Designations** `4034:148` and **Branches** `60:434` measured against it.
///
/// **Not from `Data table row` `15:54`, and that is a ruling rather than an
/// oversight.** The governed component is 950 wide and carries an 18×18 select
/// cell plus a `Bulk selection bar` `155:199`; the product implements row
/// selection nowhere, so adopting it would have meant designing a feature inside
/// a list rebuild. The owner ruled for the screen frames (`D-373` §2), and the
/// consequence is recorded there: `bulk-selection` is still in `requiredStates`
/// for all three surfaces and now has a home in neither code nor a frame.
///
/// ## A table is a desktop form
///
/// All three frames draw **card rows** at Tablet 834 and Mobile 390 — measured,
/// not assumed: `66:1690` contains no `Data table header` anywhere in it. So
/// this widget owns only the ≥1024 mode, exactly as `context.useDataTable`
/// already flips, and a compact caller renders its own card list. That is the
/// same split the legacy `AppPagedDataTable` documents, kept deliberately.
///
/// ## What it does NOT do
///
/// No sorting: the lists are server-ordered so a shared link lands on the same
/// rows (`G5-W2` §3). No selection, per the ruling above.
class AnvPagedTable<T> extends StatefulWidget {
  const AnvPagedTable({
    super.key,
    required this.fetch,
    required this.columns,
    required this.cellsBuilder,
    required this.countNoun,
    required this.countNounPlural,
    this.emptyBuilder,
    this.errorBuilder,
    this.controlBand,
    this.refreshKey,
    this.controller,
    this.onTotalChanged,
    this.onRowTap,
    this.pageSize = 50,
    this.minTableWidth = 960,
    this.loadErrorMessage = 'Could not load this page. Please retry.',
  });

  final PagedFetcher<T> fetch;

  /// One entry per column, in frame order. Exactly one should carry a [flex];
  /// it absorbs whatever the viewport has beyond the fixed tracks, which is how
  /// the frame's 960 of columns sits in a 984 card.
  final List<AnvColumn> columns;

  /// One widget per column, same length and order as [columns].
  final List<Widget> Function(BuildContext context, T item, int index)
  cellsBuilder;

  /// The footer reads "6 departments · page 1 of 1" (`600:20428`), so it needs
  /// the screen's own noun. There is no default: "records" is not a word any of
  /// these three screens uses.
  final String countNoun;
  final String countNounPlural;

  /// The screen's own empty view. Without one the contract's `empty` state
  /// block renders — which says nothing about *what* is empty, so a real screen
  /// should pass its own.
  final WidgetBuilder? emptyBuilder;
  final PagedErrorBuilder? errorBuilder;

  /// Search, filters and export. Sits in the card above the header row.
  final Widget? controlBand;

  final Object? refreshKey;
  final PagedListController? controller;
  final ValueChanged<int>? onTotalChanged;

  /// The whole row is the target when this is given. The frame draws the hover
  /// affordance on the NAME cell only, so that is where the lift is painted.
  final void Function(T item)? onRowTap;

  final int pageSize;
  final double minTableWidth;
  final String loadErrorMessage;

  @override
  State<AnvPagedTable<T>> createState() => _AnvPagedTableState<T>();
}

/// The contract stores the three 12px weights as numbers, because the Type
/// collection carries `caption` at 12/16 Regular and nothing heavier. 600 is
/// index 5 in [FontWeight.values], which runs w100…w900.
FontWeight _weight(int w) => FontWeight.values[(w ~/ 100) - 1];

/// The key on a header column track, so a test can measure a column by its name
/// rather than guessing which ancestor box belongs to it.
Key anvHeaderTrackKey(String label) => ValueKey<String>('anv-th-$label');

/// The key on a body-cell track: row index, then column index.
Key anvCellTrackKey(int row, int col) => ValueKey<String>('anv-td-$row-$col');

/// One column track. [width] is the frame's measured width; [flex] marks the
/// one column that grows.
class AnvColumn {
  const AnvColumn(
    this.label, {
    this.width,
    this.flex = 0,
    this.alignEnd = false,
    this.filter,
  }) : assert(
         width != null || flex > 0,
         'A column needs either a measured width or a flex.',
       );

  final String label;
  final double? width;
  final int flex;

  /// EMPLOYEES is the only right-aligned cell in the three frames
  /// (`600:20298`, `primaryAxisAlignItems: MAX`), because it is a count.
  final bool alignEnd;

  /// The funnel in the header cell. Null on the columns the frames leave plain.
  final AnvColumnFilter? filter;
}

class _AnvPagedTableState<T> extends State<AnvPagedTable<T>> {
  List<T> _items = <T>[];
  int _page = 1;
  int _total = 0;
  int _requestSequence = 0;
  bool _loading = true;
  Object? _error;
  int? _failedPage;
  bool _hasCompletedRequest = false;
  int? _hoveredRow;

  /// Shared by the Scrollbar and the row viewport — a bar cannot show a thumb
  /// without one, which is why this is a field and not a local.
  final ScrollController _hScroll = ScrollController();

  /// The ROWS' own vertical viewport. Separate from [_hScroll]: one
  /// controller cannot drive two views, and the header above the rows is
  /// pinned rather than scrolled with them.
  final ScrollController _vScroll = ScrollController();

  int get _pageCount => _total == 0
      ? 1
      : ((_total + widget.pageSize - 1) / widget.pageSize).floor();

  @override
  void initState() {
    super.initState();
    widget.controller?.addListener(_refresh);
    _load(1);
  }

  @override
  void didUpdateWidget(covariant AnvPagedTable<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller?.removeListener(_refresh);
      widget.controller?.addListener(_refresh);
    }
    if (oldWidget.refreshKey != widget.refreshKey ||
        oldWidget.pageSize != widget.pageSize) {
      _load(1, clearItems: true);
    }
  }

  @override
  void dispose() {
    widget.controller?.removeListener(_refresh);
    _hScroll.dispose();
    _vScroll.dispose();
    super.dispose();
  }

  void _refresh() => _load(_page);

  Future<void> _load(int requestedPage, {bool clearItems = false}) async {
    final int requestId = ++_requestSequence;
    setState(() {
      _loading = true;
      _error = null;
      _failedPage = null;
      if (clearItems) {
        _items = const <Never>[];
        _page = 1;
        _total = 0;
      }
    });
    try {
      final PagedResult<T> result = await widget.fetch(
        requestedPage,
        widget.pageSize,
      );
      // A response that lost its race must not overwrite a newer one — the
      // filters on these screens fire faster than the backend answers.
      if (!mounted || requestId != _requestSequence) return;
      final int resultPageCount = result.total == 0
          ? 1
          : ((result.total + widget.pageSize - 1) / widget.pageSize).floor();
      // Deactivating the last row on the last page leaves the caller asking for
      // a page that no longer exists; walk back rather than show an empty table.
      if (requestedPage > resultPageCount) {
        await _load(resultPageCount);
        return;
      }
      setState(() {
        _items = result.items;
        _total = result.total;
        _page = requestedPage;
        _loading = false;
        _hasCompletedRequest = true;
      });
      widget.onTotalChanged?.call(_total);
    } catch (error) {
      if (!mounted || requestId != _requestSequence) return;
      setState(() {
        _loading = false;
        _error = error;
        _failedPage = requestedPage;
        _hasCompletedRequest = true;
      });
    }
  }

  void _retry() => _load(_failedPage ?? _page);

  @override
  Widget build(BuildContext context) {
    final AnvColors c = context.anv.colors;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: c.bgSurface,
        borderRadius: BorderRadius.circular(
          AnvComponentGeometry.dataTableCardRadius,
        ),
        border: Border.all(color: c.borderSubtle),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(
          AnvComponentGeometry.dataTableCardRadius,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            if (widget.controlBand != null)
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: AnvComponentGeometry.dataTableControlBandPadX,
                  vertical: AnvComponentGeometry.dataTableControlBandPadY,
                ),
                child: widget.controlBand,
              ),
            // A failed refresh that still has rows keeps them: throwing away
            // data the user can still read is worse than showing it stale.
            if (_error != null && _items.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  AnvComponentGeometry.dataTableRowPadX,
                  0,
                  AnvComponentGeometry.dataTableRowPadX,
                  AnvSpace.s150,
                ),
                child: AnvNotice(
                  tone: AnvNoticeTone.danger,
                  title: 'Could not refresh',
                  message: widget.loadErrorMessage,
                  actionLabel: 'Retry',
                  onAction: _retry,
                ),
              ),
            // Flexible, so a tall state cannot push the footer off the card.
            // The card's Column is mainAxisSize.min: with a fixed child it hugs
            // its content, and when the parent bounds it the excess simply
            // overflowed — 208px of an empty state, in the first screen whose
            // empty copy is long enough to show it (`D-389`).
            Flexible(child: _content(context)),
            if (_hasCompletedRequest &&
                (_error == null || _items.isNotEmpty) &&
                (!_loading || _items.isNotEmpty))
              _footer(context),
          ],
        ),
      ),
    );
  }

  Widget _content(BuildContext context) {
    if (_loading && _items.isEmpty) {
      return _stateSlot(
        const AnvStateBlock(
          state: AnvState.loading,
          title: 'Loading',
          message: 'Fetching records…',
        ),
      );
    }
    if (_error != null && _items.isEmpty) {
      return _stateSlot(
        widget.errorBuilder?.call(context, _error!, _retry) ??
            AnvStateBlock(
              state: AnvState.error,
              title: 'Could not load',
              message: widget.loadErrorMessage,
              actionLabel: 'Retry',
              onAction: _retry,
            ),
      );
    }
    if (_items.isEmpty) {
      return _stateSlot(
        widget.emptyBuilder?.call(context) ??
            const AnvStateBlock(
              state: AnvState.empty,
              title: 'Nothing here yet',
              message: 'When records are added they appear here.',
            ),
      );
    }
    return _table(context);
  }

  /// Every state keeps the header above it. Without that the column filters go
  /// with the rows, and a filter that returns nothing becomes a filter the user
  /// cannot clear.
  Widget _stateSlot(Widget state) => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: <Widget>[
      // The header needs the SAME width treatment the loaded table gets. It did
      // not have it: `_table` wraps its header in `SizedBox(width: w)` and a
      // horizontal scroller, and this slot drew the bare Row — so on any screen
      // whose columns are wider than the card, every empty, loading and error
      // state overflowed. Lead inbox is the first one wide enough to show it
      // (`D-389`); 180px of columns simply ran off the card.
      //
      // The STATE itself is deliberately not widened: a "no results" message
      // belongs in the visible width, not 1371px out to the right.
      LayoutBuilder(
        builder: (BuildContext context, BoxConstraints constraints) {
          final double w = constraints.maxWidth > widget.minTableWidth
              ? constraints.maxWidth
              : widget.minTableWidth;
          final Widget header = SizedBox(width: w, child: _headerRow(context));
          if (constraints.maxWidth >= widget.minTableWidth) return header;
          // No controller: `_hScroll` already drives the loaded table's
          // scroller, and one controller cannot be attached to two views.
          return SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: header,
          );
        },
      ),
      // Flexible + a scroller: a screen's empty state is as tall as its copy and
      // its actions, and the card's Column is mainAxisSize.min inside a bounded
      // parent — so a tall one overflowed the card by 208px rather than fitting
      // (`D-389`). It scrolls inside the card now, which is where `288:15822`
      // says the empty state lives: "inside this card, above the pagination
      // footer".
      Flexible(
        child: SingleChildScrollView(
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: AnvSpace.s300),
            child: state,
          ),
        ),
      ),
    ],
  );

  Widget _table(BuildContext context) {
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final double w = constraints.maxWidth > widget.minTableWidth
            ? constraints.maxWidth
            : widget.minTableWidth;

        // THE ROWS NEED A VERTICAL VIEWPORT OF THEIR OWN.
        //
        // A page is 50 rows — 2654px of them at the contract's 52 plus the
        // 54-tall header. Every screen that mounts this table in an `Expanded`
        // (Lead inbox, Employees, Branches, My tasks) hands it a TIGHT height
        // of roughly 700, so without a scroller the Column simply overflowed:
        // a probe at 1280x600 with 50 rows threw `A RenderFlex overflowed by
        // 2110 pixels on the bottom` and found ZERO scrollables inside the
        // table. Rows 13-50 were painted nowhere and reachable by nothing,
        // while the footer went on saying "50 rows". `AppPagedDataTable`, the
        // widget this replaced, wrapped the whole table in a vertical
        // `SingleChildScrollView`; that was lost in `D-380` and found by the
        // ship-readiness audit (`D-397`).
        //
        // The header is PINNED rather than scrolled with the rows — the same
        // shape `_stateSlot` already uses, and the reason the column filters
        // stay reachable at row 40.
        //
        // When the height is UNBOUNDED the rows must not get a viewport at
        // all: Departments and Designations mount this table inside a
        // `ListView`, and a `SingleChildScrollView` in an unbounded parent
        // throws "Vertical viewport was given unbounded height". There the
        // outer list is the scroller and a plain Column is correct.
        final bool bounded = constraints.maxHeight.isFinite;
        final Widget rows = Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            for (int i = 0; i < _items.length; i++) _row(context, i),
          ],
        );
        final Widget body = SizedBox(
          width: w,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              _headerRow(context),
              if (bounded)
                Flexible(
                  child: SingleChildScrollView(
                    controller: _vScroll,
                    child: rows,
                  ),
                )
              else
                rows,
            ],
          ),
        );
        if (constraints.maxWidth >= widget.minTableWidth) return body;
        return Scrollbar(
          controller: _hScroll,
          child: SingleChildScrollView(
            controller: _hScroll,
            scrollDirection: Axis.horizontal,
            child: body,
          ),
        );
      },
    );
  }

  Widget _headerRow(BuildContext context) {
    final AnvColors c = context.anv.colors;
    return Container(
      height: AnvComponentGeometry.dataTableHeaderHeight,
      color: c.actionPrimaryBg,
      padding: const EdgeInsets.symmetric(
        horizontal: AnvComponentGeometry.dataTableRowPadX,
      ),
      child: Row(
        children: <Widget>[
          for (int i = 0; i < widget.columns.length; i++) ...<Widget>[
            if (i > 0)
              const SizedBox(width: AnvComponentGeometry.dataTableCellGap),
            _track(
              widget.columns[i],
              key: anvHeaderTrackKey(widget.columns[i].label),
              Align(
                alignment: widget.columns[i].alignEnd
                    ? Alignment.centerRight
                    : Alignment.centerLeft,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Flexible(
                      child: Text(
                        widget.columns[i].label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AnvType.caption.copyWith(
                          color: c.actionPrimaryFg,
                          fontWeight: _weight(
                            AnvComponentGeometry.dataTableHeaderWeight,
                          ),
                        ),
                      ),
                    ),
                    if (widget.columns[i].filter != null) ...<Widget>[
                      const SizedBox(
                        width: AnvComponentGeometry.dataTableFunnelGap,
                      ),
                      _ColumnFilterButton(filter: widget.columns[i].filter!),
                    ],
                  ],
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _row(BuildContext context, int index) {
    final AnvColors c = context.anv.colors;
    final T item = _items[index];
    final bool hovered = _hoveredRow == index;
    final List<Widget> cells = widget.cellsBuilder(context, item, index);
    assert(
      cells.length == widget.columns.length,
      'cellsBuilder returned ${cells.length} cells for '
      '${widget.columns.length} columns.',
    );

    final Widget row = SizedBox(
      // The frame's 52 INCLUDES its 1px inside stroke, and a DecoratedBox paints
      // without taking part in layout — which is the whole reason it is used
      // here instead of a Container border.
      height: AnvComponentGeometry.dataTableRowHeight,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: hovered ? c.bgHover : c.bgSurface,
          border: Border(bottom: BorderSide(color: c.borderSubtle)),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: AnvComponentGeometry.dataTableRowPadX,
          ),
          child: Row(
            children: <Widget>[
              for (int i = 0; i < widget.columns.length; i++) ...<Widget>[
                if (i > 0)
                  const SizedBox(width: AnvComponentGeometry.dataTableCellGap),
                _track(
                  widget.columns[i],
                  key: anvCellTrackKey(index, i),
                  Align(
                    alignment: widget.columns[i].alignEnd
                        ? Alignment.centerRight
                        : Alignment.centerLeft,
                    // `cell · name (hover)` 600:20326 — the lift is on the FIRST
                    // cell only, at radius 6 inside an 8 inset.
                    child: i == 0 && hovered
                        ? DecoratedBox(
                            decoration: BoxDecoration(
                              color: c.bgSurface,
                              borderRadius: BorderRadius.circular(
                                AnvComponentGeometry.dataTableHoverCellRadius,
                              ),
                            ),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal:
                                    AnvComponentGeometry.dataTableHoverCellPadX,
                              ),
                              child: cells[i],
                            ),
                          )
                        : cells[i],
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );

    return MouseRegion(
      onEnter: (_) => setState(() => _hoveredRow = index),
      onExit: (_) => setState(() => _hoveredRow = null),
      child: widget.onRowTap == null
          ? row
          : GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => widget.onRowTap!(item),
              child: row,
            ),
    );
  }

  /// A column track, keyed so a test can measure the track itself rather than
  /// guessing which ancestor box belongs to the column.
  Widget _track(AnvColumn col, Widget child, {required Key key}) => col.flex > 0
      ? Expanded(key: key, flex: col.flex, child: child)
      : SizedBox(key: key, width: col.width, child: child);

  Widget _footer(BuildContext context) {
    final AnvColors c = context.anv.colors;
    final String noun = _total == 1 ? widget.countNoun : widget.countNounPlural;
    return Container(
      height: AnvComponentGeometry.dataTableFooterHeight,
      color: c.bgSunken,
      padding: const EdgeInsets.symmetric(
        horizontal: AnvComponentGeometry.dataTableFooterPadX,
      ),
      child: Row(
        children: <Widget>[
          Expanded(
            child: Text(
              '$_total $noun · page $_page of $_pageCount',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AnvType.caption.copyWith(
                color: c.textSecondary,
                fontWeight: _weight(AnvComponentGeometry.dataTableFooterWeight),
              ),
            ),
          ),
          _pager(context),
        ],
      ),
    );
  }

  Widget _pager(BuildContext context) {
    final bool first = _page <= 1;
    final bool last = _page >= _pageCount;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        _pagerButton(context, '«', 'First page', first, () => _load(1)),
        const SizedBox(width: AnvComponentGeometry.dataTablePagerGap),
        _pagerButton(
          context,
          '‹',
          'Previous page',
          first,
          () => _load(_page - 1),
        ),
        const SizedBox(width: AnvComponentGeometry.dataTablePagerGap),
        _pagerButton(context, '$_page', null, true, null),
        const SizedBox(width: AnvComponentGeometry.dataTablePagerGap),
        _pagerButton(context, '›', 'Next page', last, () => _load(_page + 1)),
        const SizedBox(width: AnvComponentGeometry.dataTablePagerGap),
        _pagerButton(context, '»', 'Last page', last, () => _load(_pageCount)),
      ],
    );
  }

  Widget _pagerButton(
    BuildContext context,
    String glyph,
    String? tooltip,
    bool disabled,
    VoidCallback? onTap,
  ) {
    final AnvColors c = context.anv.colors;
    final Widget box = SizedBox(
      width: AnvComponentGeometry.dataTablePagerButton,
      height: AnvComponentGeometry.dataTablePagerHeight,
      child: Center(
        child: Text(
          glyph,
          style: AnvType.labelSm.copyWith(
            color: disabled ? c.textTertiary : c.textPrimary,
          ),
        ),
      ),
    );
    if (disabled || onTap == null) return box;
    final Widget tappable = Material(
      type: MaterialType.transparency,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(AnvRadius.r8),
        child: box,
      ),
    );
    return tooltip == null
        ? tappable
        : Tooltip(message: tooltip, child: tappable);
  }
}

/// The in-cell metadata tag — a branch name, a headcount.
///
/// **This is not [AnvChip].** `branch-tag` `600:20309` and `count-pill`
/// `600:20314` are 20 tall with no indicator and carry *metadata*; `Status chip`
/// `11:24` is 24 tall with an 8px dot and carries *state*. The same frame uses
/// both, side by side in one row, so the distinction is the design's and not an
/// inference. On the card bands the tag becomes a real chip — measured at
/// 24/4-10-4-8/gap 6 on `67:1941` and `66:1690`, which is `11:24`'s geometry
/// with a neutral fill — so a compact caller should use [AnvChip] instead.
class AnvTableTag extends StatelessWidget {
  const AnvTableTag(this.label, {super.key});

  final String label;

  @override
  Widget build(BuildContext context) {
    final AnvColors c = context.anv.colors;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: c.bgSunken,
        borderRadius: BorderRadius.circular(
          AnvComponentGeometry.dataTableTagRadius,
        ),
        border: Border.all(color: c.borderSubtle),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: AnvComponentGeometry.dataTableTagPadX,
          vertical: AnvComponentGeometry.dataTableTagPadY,
        ),
        child: Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: AnvType.caption.copyWith(
            color: c.textSecondary,
            fontWeight: _weight(AnvComponentGeometry.dataTableTagWeight),
          ),
        ),
      ),
    );
  }
}

/// One option in an [AnvColumnFilter].
class AnvFilterOption {
  const AnvFilterOption(this.value, this.label);
  final String? value;
  final String label;
}

/// A column-header filter.
///
/// The frames draw it as a **12×12 `funnel`** sitting `6` after the column
/// label, inside the header cell itself — `600:20294` on BRANCH, `600:20297` on
/// HEAD and `600:20302` on STATUS. That is exactly the three the code already
/// filters on (`columnFilters: {1, 2, 4}`), so this is a case where the frame
/// and the repository agree and neither had to give way.
class AnvColumnFilter {
  const AnvColumnFilter({
    required this.label,
    required this.allLabel,
    required this.value,
    required this.options,
    required this.onChanged,
    this.contains = false,
  });

  /// "Branch". Names the filter in its menu and its tooltip.
  final String label;

  /// The clear row — "All branches". Selecting it passes null.
  final String allLabel;

  final String? value;
  final List<AnvFilterOption> options;
  final ValueChanged<String?> onChanged;

  /// A CONTAINS filter: the funnel opens a text field instead of a value list.
  ///
  /// Four of Employees' columns and three of Lead inbox's are contains filters
  /// (the 16-Jul-2026 owner order), and they were adopted by passing an EMPTY
  /// `options` list in the belief that the menu would notice and draw an input.
  /// It did not — the menu renders one row per option and nothing else, so the
  /// seven funnels opened a menu holding only "All names" and those filters
  /// could not be set from the UI at all. The value was still sent to the API
  /// and still frozen into the CSV export, so the plumbing was live and
  /// unreachable. Found by the ship-readiness audit (`D-397`).
  final bool contains;

  bool get isActive => value != null && value!.isNotEmpty;
}

/// The funnel, and the menu it opens.
class _ColumnFilterButton extends StatefulWidget {
  const _ColumnFilterButton({required this.filter});

  final AnvColumnFilter filter;

  @override
  State<_ColumnFilterButton> createState() => _ColumnFilterButtonState();
}

class _ColumnFilterButtonState extends State<_ColumnFilterButton> {
  final OverlayPortalController _portal = OverlayPortalController();
  final LayerLink _link = LayerLink();

  /// Only a contains filter uses this; it is seeded from the live value each
  /// time the menu opens so the field shows what is currently applied.
  final TextEditingController _text = TextEditingController();

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  void _open() {
    if (widget.filter.contains) {
      _text.text = widget.filter.value ?? '';
      _text.selection = TextSelection.collapsed(offset: _text.text.length);
    }
    _portal.show();
  }

  @override
  Widget build(BuildContext context) {
    final AnvColors c = context.anv.colors;
    final AnvColumnFilter f = widget.filter;
    return CompositedTransformTarget(
      link: _link,
      child: OverlayPortal(
        controller: _portal,
        overlayChildBuilder: (BuildContext _) => _menu(context),
        child: Tooltip(
          message: f.isActive ? '${f.label} filter — active' : f.label,
          child: Material(
            type: MaterialType.transparency,
            child: InkWell(
              onTap: _open,
              borderRadius: BorderRadius.circular(AnvRadius.r4),
              child: SizedBox(
                width: AnvComponentGeometry.dataTableFunnel,
                height: AnvComponentGeometry.dataTableFunnel,
                child: Icon(
                  Icons.filter_alt_outlined,
                  size: AnvComponentGeometry.dataTableFunnel,
                  // An active filter has to be visible on the solid header, or
                  // a list that is silently filtered looks like a list that is
                  // simply short.
                  color: f.isActive
                      ? c.actionPrimaryFg
                      : c.actionPrimaryFg.withValues(alpha: 0.72),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _menu(BuildContext context) {
    final AnvColumnFilter f = widget.filter;
    final AnvColors c = context.anv.colors;
    return Stack(
      children: <Widget>[
        Positioned.fill(
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: _portal.hide,
            child: const SizedBox.expand(),
          ),
        ),
        CompositedTransformFollower(
          link: _link,
          targetAnchor: Alignment.bottomLeft,
          followerAnchor: Alignment.topLeft,
          offset: const Offset(0, AnvSpace.s50),
          child: Align(
            alignment: Alignment.topLeft,
            child: AnvTheme(
              child: Material(
                type: MaterialType.transparency,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: c.bgSurfaceRaised,
                    borderRadius: BorderRadius.circular(
                      AnvComponentGeometry.menuRadius,
                    ),
                    border: Border.all(color: c.borderDefault),
                  ),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(
                      minWidth: 200,
                      maxWidth: 320,
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        vertical: AnvComponentGeometry.menuPadY,
                      ),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: <Widget>[
                          if (f.contains) ...<Widget>[
                            Padding(
                              padding: const EdgeInsets.fromLTRB(
                                AnvComponentGeometry.menuItemPadX,
                                AnvSpace.s100,
                                AnvComponentGeometry.menuItemPadX,
                                AnvSpace.s100,
                              ),
                              child: TextField(
                                controller: _text,
                                autofocus: true,
                                textInputAction: TextInputAction.search,
                                decoration: InputDecoration(
                                  isDense: true,
                                  hintText: f.label,
                                ),
                                onSubmitted: (String v) {
                                  _portal.hide();
                                  final String t = v.trim();
                                  widget.filter.onChanged(t.isEmpty ? null : t);
                                },
                              ),
                            ),
                          ],
                          _row(context, null, f.allLabel, f.value == null),
                          for (final AnvFilterOption o in f.options)
                            _row(context, o.value, o.label, f.value == o.value),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _row(
    BuildContext context,
    String? value,
    String label,
    bool selected,
  ) {
    final AnvColors c = context.anv.colors;
    return InkWell(
      onTap: () {
        _portal.hide();
        widget.filter.onChanged(value);
      },
      child: Container(
        height: AnvComponentGeometry.menuItemHeight,
        alignment: Alignment.centerLeft,
        color: selected ? c.bgSelected : null,
        padding: const EdgeInsets.symmetric(
          horizontal: AnvComponentGeometry.menuItemPadX,
        ),
        child: Row(
          children: <Widget>[
            Expanded(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AnvType.bodyMd.copyWith(
                  color: selected ? c.navActiveFg : c.textPrimary,
                ),
              ),
            ),
            if (selected) ...<Widget>[
              const SizedBox(width: AnvComponentGeometry.menuItemGap),
              Icon(
                Icons.check_rounded,
                size: AnvComponentGeometry.menuIcon,
                color: c.navActiveFg,
              ),
            ],
          ],
        ),
      ),
    );
  }
}
