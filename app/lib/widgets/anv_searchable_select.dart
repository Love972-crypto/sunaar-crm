import 'dart:math' as math;

import 'package:anvatrix_ds/anvatrix_ds.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// A select whose options are searchable — the single largest blocker in wave
/// W2, imported by 13 of its 19 screens.
///
/// Assembled from four approved components in Figma file
/// `bIRI07j8SI8A8AOzCxHGfg`, measured 9-Sep-2026 (`D-369`):
/// **Select** `34:61` (the trigger, and the open panel at `State=Open`),
/// **Text field** `13:39` (the search control),
/// **Menu** `34:70` (the anchored surface's radius, padding and shadow), and
/// **Bottom sheet (mobile)** `34:92` (the whole mobile presentation).
///
/// ## It changes shape at the band, and that is a ruling, not a preference
///
/// `AppSearchableSelect` opens an anchored dropdown at 390 exactly as it does at
/// 1280. The governed component `34:92` says otherwise, in its own description:
/// *"Mobile bottom sheet — what a Dialog, Select or Menu becomes below the
/// tablet band"*, with *"rows 52px so they clear the 44px touch minimum"*.
/// `Drawer` `36:74` says the same: *"Below the tablet band it becomes the Bottom
/// sheet."*
///
/// On 3-Sep-2026 the owner was asked which authority moves when a governed
/// component description and a shipped widget disagree about presentation, and
/// ruled **for the design system** (`D-240`). So the band switch is in the first
/// version rather than deferred — a faithful "close to a rename" port would have
/// baked the ruled-against presentation into 13 screens.
///
/// ## What it deliberately does not carry
///
/// Six parameters serve all 13 W2 call sites, so six is what it has. Seven more
/// exist on the legacy widget and are used only by the **filter layer**
/// (`filter_bar`, `filter_toolbar`, `app_table_header_filter`,
/// `pipeline_filters_sheet`) — `showLabel`, `onClear`, `minTriggerHeight`,
/// `menuMinWidth`, `compactIconBoxed`, `tableHeaderTrigger`,
/// `tableHeaderLabel`. Those are a second migration, not this one, and the
/// legacy file cannot be deleted until they move: `FilterSpec.options` is typed
/// to `AppSearchableItem<String?>` and pins the old item class in place.
///
/// Three more are dead in the whole of `app/lib` and are not built at all:
/// `dark` (0 of 118 call sites, and the widest branch in the legacy widget),
/// `compactSubtitle` (0) and `autofocusSearch` (0).

/// One option. `value` + `label` are positional because 101 of 101 W2
/// constructions pass exactly those two.
class AnvSearchableItem<T> {
  const AnvSearchableItem(
    this.value,
    this.label, {
    this.searchText,
    this.icon,
    this.leading,
  }) : assert(
         icon == null || leading == null,
         'Pass icon or leading, not both — they occupy the same slot.',
       );

  final T value;
  final String label;

  /// Extra text the search matches on but never displays — a role, a category,
  /// a template body. Dropping it silently degrades search rather than breaking
  /// it, which is why it is carried: 5 of 101 W2 items rely on it.
  final String? searchText;

  /// A leading glyph. [leading] takes an arbitrary widget for the one case with
  /// no Material equivalent (a FontAwesome Instagram mark).
  final IconData? icon;
  final Widget? leading;

  bool matches(String query) {
    if (query.isEmpty) return true;
    final String q = query.toLowerCase();
    return label.toLowerCase().contains(q) ||
        (searchText?.toLowerCase().contains(q) ?? false);
  }
}

class AnvSearchableSelect<T> extends StatefulWidget {
  const AnvSearchableSelect({
    super.key,
    required this.value,
    required this.label,
    required this.items,
    required this.onChanged,
    this.icon,
    this.searchHint = 'Search…',
    this.helper,
  });

  /// The current value. **Never asserted to be in [items]**: three W2 screens
  /// append a synthetic row so a stored id absent from the loaded list still
  /// renders a name instead of a blank trigger.
  final T value;

  /// The field caption, and the placeholder — an unmatched value shows
  /// "Select {label}".
  final String label;

  final List<AnvSearchableItem<T>> items;

  /// Nullable on purpose. Six of the thirteen W2 sites are `String?` with an
  /// explicit null row ("No manager", "—"); the seven non-nullable ones already
  /// coalesce at the call site.
  final ValueChanged<T?> onChanged;

  final IconData? icon;
  final String searchHint;

  /// The sentence under the trigger. `AnvField` puts its helper in the
  /// `InputDecoration`'s own slot; a Select has no `InputDecoration`, so the
  /// same three values — `field.gap` 6, `caption`, `text/tertiary` — are spelt
  /// out here rather than approximated.
  ///
  /// Added 11-Sep-2026 (`D-384`): New branch `600:21259` and `600:21271` draw a
  /// helper under Manager and Status, and both are Selects in code.
  final String? helper;

  @override
  State<AnvSearchableSelect<T>> createState() => _AnvSearchableSelectState<T>();
}

class _AnvSearchableSelectState<T> extends State<AnvSearchableSelect<T>> {
  final LayerLink _link = LayerLink();
  final OverlayPortalController _portal = OverlayPortalController();

  AnvSearchableItem<T>? get _selected {
    for (final AnvSearchableItem<T> i in widget.items) {
      if (i.value == widget.value) return i;
    }
    return null;
  }

  bool get _isCompact =>
      anvBandFor(MediaQuery.sizeOf(context).width).name == 'mobile';

  Future<void> _open() async {
    if (_isCompact) {
      // The ruling: below the tablet band a Select becomes the bottom sheet.
      final _Choice<T>? picked = await showModalBottomSheet<_Choice<T>>(
        context: context,
        isScrollControlled: true,
        backgroundColor: Colors.transparent,
        builder: (BuildContext sheetContext) => AnvTheme(
          child: _OptionSurface<T>(
            compact: true,
            title: widget.label,
            searchHint: widget.searchHint,
            items: widget.items,
            selected: widget.value,
          ),
        ),
      );
      if (picked != null) widget.onChanged(picked.value);
      return;
    }
    _portal.show();
  }

  @override
  Widget build(BuildContext context) {
    final AnvColors c = context.anv.colors;
    final AnvSearchableItem<T>? sel = _selected;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Text(
          widget.label,
          style: AnvType.labelSm.copyWith(color: c.textSecondary),
        ),
        const SizedBox(height: AnvSpace.s75),
        CompositedTransformTarget(
          link: _link,
          child: OverlayPortal(
            controller: _portal,
            overlayChildBuilder: (BuildContext overlayContext) =>
                _AnchoredPanel<T>(
                  link: _link,
                  anchorContext: context,
                  searchHint: widget.searchHint,
                  items: widget.items,
                  selected: widget.value,
                  onClose: _portal.hide,
                  onPicked: (_Choice<T> ch) {
                    _portal.hide();
                    widget.onChanged(ch.value);
                  },
                ),
            child: AnvFieldTrigger(
              icon: widget.icon,
              text: sel?.label ?? 'Select ${widget.label}',
              muted: sel == null,
              onTap: _open,
            ),
          ),
        ),
        if (widget.helper != null) ...<Widget>[
          const SizedBox(height: AnvSpace.s75),
          Text(
            widget.helper!,
            style: AnvType.caption.copyWith(color: c.textTertiary),
          ),
        ],
      ],
    );
  }
}

/// A picked option. A nullable `T` cannot be returned from a sheet directly —
/// `null` would be indistinguishable from "dismissed without choosing", and six
/// of the thirteen W2 sites have a real null row.
class _Choice<T> {
  const _Choice(this.value);
  final T value;
}

/// The closed field. Select `34:61`: a 40-tall control at radius 8 inside a
/// 44-tall wrapper whose 2px inset is the focus-ring gap.
///
/// **Public since `D-386`**, because a date field is the same thing: a closed
/// control that opens a picker. Lead form `600:20968` draws Date of birth as a
/// plain Text field — it has no component of its own — so the choice was between
/// a third hand-built field shape and reusing the one that is already measured.
/// Only [trailing] varies: a Select ends in a chevron, a date field in a
/// calendar or a clear button.
class AnvFieldTrigger extends StatelessWidget {
  const AnvFieldTrigger({
    super.key,
    required this.text,
    required this.muted,
    required this.onTap,
    this.icon,
    this.trailing,
  });

  final String text;
  final bool muted;
  final VoidCallback onTap;
  final IconData? icon;

  /// Defaults to the Select's chevron when null.
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final AnvColors c = context.anv.colors;
    return Material(
      type: MaterialType.transparency,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(AnvComponentGeometry.fieldRadius),
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: c.bgSurface,
            border: Border.all(
              color: c.borderControl,
              width: AnvComponentGeometry.dividerThickness,
            ),
            borderRadius: BorderRadius.circular(
              AnvComponentGeometry.fieldRadius,
            ),
          ),
          child: ConstrainedBox(
            constraints: const BoxConstraints(
              minHeight: AnvComponentGeometry.fieldHeight,
            ),
            child: Padding(
              padding: const EdgeInsets.only(left: 12, right: 10),
              child: Row(
                children: <Widget>[
                  if (icon != null) ...<Widget>[
                    Icon(
                      icon,
                      size: AnvComponentGeometry.menuIcon,
                      color: c.textTertiary,
                    ),
                    const SizedBox(width: AnvComponentGeometry.menuItemGap),
                  ],
                  Expanded(
                    child: Text(
                      text,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AnvType.bodyMd.copyWith(
                        color: muted ? c.textTertiary : c.textPrimary,
                      ),
                    ),
                  ),
                  trailing ??
                      Icon(
                        Icons.expand_more_rounded,
                        size: AnvComponentGeometry.menuIcon,
                        color: c.textTertiary,
                      ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The desktop and tablet surface: the Select's own open panel, anchored under
/// the trigger, with a scrim that closes it.
class _AnchoredPanel<T> extends StatelessWidget {
  const _AnchoredPanel({
    required this.link,
    required this.anchorContext,
    required this.searchHint,
    required this.items,
    required this.selected,
    required this.onClose,
    required this.onPicked,
  });

  final LayerLink link;
  final BuildContext anchorContext;
  final String searchHint;
  final List<AnvSearchableItem<T>> items;
  final T selected;
  final VoidCallback onClose;
  final ValueChanged<_Choice<T>> onPicked;

  @override
  Widget build(BuildContext context) {
    final RenderBox? box = anchorContext.findRenderObject() as RenderBox?;
    final double width = box?.size.width ?? 280;
    final Size screen = MediaQuery.sizeOf(context);
    final double anchorTop = box?.localToGlobal(Offset.zero).dy ?? 0;
    final double anchorBottom = anchorTop + (box?.size.height ?? 0);
    // Flip up when there is more room above. 320 is the panel's own comfortable
    // height, not a contract value — the contract fixes the ROW, not the count.
    final double below = screen.height - anchorBottom;
    final bool flip = below < 320 && anchorBottom > below;
    // A flipped panel grows UP from the trigger, so the room it has is what is
    // above the field, not everything down to the field's bottom edge.
    final double maxHeight = math.max(160, (flip ? anchorTop : below) - 24);

    return Stack(
      children: <Widget>[
        Positioned.fill(
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: onClose,
            child: const SizedBox.expand(),
          ),
        ),
        CompositedTransformFollower(
          link: link,
          targetAnchor: flip ? Alignment.topLeft : Alignment.bottomLeft,
          followerAnchor: flip ? Alignment.bottomLeft : Alignment.topLeft,
          offset: Offset(0, flip ? -AnvSpace.s50 : AnvSpace.s50),
          // The follower is as large as the overlay, so the panel must sit in
          // the corner that is pinned to the trigger. Pinned bottom-left with
          // the panel left at the top, a flipped list was laid out a whole
          // screen above the field and never seen.
          child: Align(
            alignment: flip ? Alignment.bottomLeft : Alignment.topLeft,
            child: SizedBox(
              width: width,
              child: ConstrainedBox(
                constraints: BoxConstraints(maxHeight: maxHeight),
                child: AnvTheme(
                  child: _OptionSurface<T>(
                    compact: false,
                    title: null,
                    searchHint: searchHint,
                    items: items,
                    selected: selected,
                    onPicked: onPicked,
                    onClose: onClose,
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// The shared surface: a search control over a list of options. Its shell is the
/// only thing that differs by band.
class _OptionSurface<T> extends StatefulWidget {
  const _OptionSurface({
    required this.compact,
    required this.title,
    required this.searchHint,
    required this.items,
    required this.selected,
    this.onPicked,
    this.onClose,
  });

  final bool compact;

  /// The sheet's heading. Null on the anchored panel, which sits under a trigger
  /// that already names the field.
  final String? title;

  final String searchHint;
  final List<AnvSearchableItem<T>> items;
  final T selected;

  /// Set on the anchored panel. The sheet returns its choice through the
  /// navigator instead.
  final ValueChanged<_Choice<T>>? onPicked;
  final VoidCallback? onClose;

  @override
  State<_OptionSurface<T>> createState() => _OptionSurfaceState<T>();
}

class _OptionSurfaceState<T> extends State<_OptionSurface<T>> {
  final TextEditingController _query = TextEditingController();
  final FocusNode _searchFocus = FocusNode();
  final ScrollController _scroll = ScrollController();
  int _highlight = 0;

  List<AnvSearchableItem<T>> get _filtered => widget.items
      .where((AnvSearchableItem<T> i) => i.matches(_query.text))
      .toList();

  @override
  void initState() {
    super.initState();
    final List<AnvSearchableItem<T>> all = widget.items;
    _highlight = math.max(
      0,
      all.indexWhere((AnvSearchableItem<T> i) => i.value == widget.selected),
    );
  }

  @override
  void dispose() {
    _query.dispose();
    _searchFocus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _pick(AnvSearchableItem<T> item) {
    if (widget.onPicked != null) {
      widget.onPicked!(_Choice<T>(item.value));
    } else {
      Navigator.of(context).pop(_Choice<T>(item.value));
    }
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final List<AnvSearchableItem<T>> list = _filtered;
    if (event.logicalKey == LogicalKeyboardKey.escape) {
      if (widget.onClose != null) {
        widget.onClose!();
      } else {
        Navigator.of(context).maybePop();
      }
      return KeyEventResult.handled;
    }
    if (list.isEmpty) return KeyEventResult.ignored;
    if (event.logicalKey == LogicalKeyboardKey.arrowDown) {
      setState(() => _highlight = math.min(list.length - 1, _highlight + 1));
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowUp) {
      setState(() => _highlight = math.max(0, _highlight - 1));
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.enter) {
      _pick(list[_highlight.clamp(0, list.length - 1)]);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final AnvColors c = context.anv.colors;
    final bool compact = widget.compact;
    final List<AnvSearchableItem<T>> list = _filtered;

    final Widget search = Padding(
      padding: EdgeInsets.fromLTRB(
        compact
            ? AnvComponentGeometry.bottomSheetRowPadX
            : AnvComponentGeometry.selectPanelRowPadX,
        AnvSpace.s50,
        compact
            ? AnvComponentGeometry.bottomSheetRowPadX
            : AnvComponentGeometry.selectPanelRowPadX,
        AnvSpace.s100,
      ),
      // The approved Text field CONTROL, without its label — the frames draw no
      // search box inside either surface, so this is the field component doing
      // the job it already does elsewhere rather than a new treatment.
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: c.bgSurface,
          border: Border.all(
            color: c.borderControl,
            width: AnvComponentGeometry.dividerThickness,
          ),
          borderRadius: BorderRadius.circular(AnvComponentGeometry.fieldRadius),
        ),
        child: ConstrainedBox(
          constraints: const BoxConstraints(
            minHeight: AnvComponentGeometry.fieldHeight,
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Row(
              children: <Widget>[
                Icon(
                  Icons.search_rounded,
                  size: AnvComponentGeometry.menuIcon,
                  color: c.textTertiary,
                ),
                const SizedBox(width: AnvComponentGeometry.menuItemGap),
                Expanded(
                  child: Focus(
                    focusNode: _searchFocus,
                    onKeyEvent: _onKey,
                    child: TextField(
                      controller: _query,
                      autofocus: true,
                      style: AnvType.bodyMd.copyWith(color: c.textPrimary),
                      decoration: InputDecoration(
                        isDense: true,
                        border: InputBorder.none,
                        hintText: widget.searchHint,
                        hintStyle: AnvType.bodyMd.copyWith(
                          color: c.textTertiary,
                        ),
                      ),
                      onChanged: (_) => setState(() => _highlight = 0),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );

    final Widget options = list.isEmpty
        ? Padding(
            padding: EdgeInsets.symmetric(
              horizontal: compact
                  ? AnvComponentGeometry.bottomSheetRowPadX
                  : AnvComponentGeometry.selectPanelRowPadX,
              vertical: AnvSpace.s200,
            ),
            child: Text(
              'No matches',
              style: AnvType.bodyMd.copyWith(color: c.textTertiary),
            ),
          )
        : ListView.builder(
            controller: _scroll,
            shrinkWrap: true,
            padding: EdgeInsets.zero,
            itemCount: list.length,
            itemBuilder: (BuildContext _, int i) => _Row<T>(
              item: list[i],
              compact: compact,
              selected: list[i].value == widget.selected,
              highlighted: i == _highlight,
              onTap: () => _pick(list[i]),
            ),
          );

    if (!compact) {
      // Select 34:61 State=Open — radius 10, 6px vertical padding, an inside
      // 1px border/subtle on bg/surface-raised, and the Menu's drop shadow.
      return DecoratedBox(
        decoration: BoxDecoration(
          color: c.bgSurfaceRaised,
          border: Border.all(
            color: c.borderSubtle,
            width: AnvComponentGeometry.dividerThickness,
          ),
          borderRadius: BorderRadius.circular(
            AnvComponentGeometry.selectPanelRadius,
          ),
          boxShadow: <BoxShadow>[
            BoxShadow(
              color: c.bgInverse.withValues(alpha: 0.12),
              blurRadius: 24,
              offset: const Offset(0, 8),
            ),
          ],
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(
            vertical: AnvComponentGeometry.selectPanelPadY,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              search,
              Flexible(child: options),
            ],
          ),
        ),
      );
    }

    // Bottom sheet (mobile) 34:92 — top corners 16, a grab handle, an explicit
    // close beside the title, and bottom padding that clears the home indicator.
    return SafeArea(
      top: false,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: c.bgSurfaceRaised,
          borderRadius: const BorderRadius.vertical(
            top: Radius.circular(AnvComponentGeometry.bottomSheetRadiusTop),
          ),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Padding(
              padding: const EdgeInsets.only(
                top: AnvComponentGeometry.bottomSheetHandlePadTop,
                bottom: AnvComponentGeometry.bottomSheetHandlePadBottom,
              ),
              child: Container(
                width: AnvComponentGeometry.bottomSheetHandleW,
                height: AnvComponentGeometry.bottomSheetHandleH,
                decoration: BoxDecoration(
                  color: c.borderDefault,
                  borderRadius: BorderRadius.circular(AnvRadius.pill),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(
                AnvComponentGeometry.bottomSheetTitlePadX,
                AnvComponentGeometry.bottomSheetTitlePadTop,
                AnvComponentGeometry.bottomSheetTitlePadX,
                AnvComponentGeometry.bottomSheetTitlePadBottom,
              ),
              child: Row(
                children: <Widget>[
                  Expanded(
                    child: Text(
                      widget.title ?? '',
                      style: AnvType.headingSm.copyWith(color: c.textPrimary),
                    ),
                  ),
                  // "A grab handle and an explicit close both dismiss it; swipe
                  // alone is never the only way out" — 34:92's own description.
                  IconButton(
                    onPressed: () => Navigator.of(context).maybePop(),
                    iconSize: AnvComponentGeometry.bottomSheetClose,
                    icon: const Icon(Icons.close_rounded),
                    color: c.textSecondary,
                    tooltip: 'Close',
                  ),
                ],
              ),
            ),
            search,
            Flexible(child: options),
            const SizedBox(height: AnvComponentGeometry.bottomSheetBottomInset),
          ],
        ),
      ),
    );
  }
}

class _Row<T> extends StatelessWidget {
  const _Row({
    required this.item,
    required this.compact,
    required this.selected,
    required this.highlighted,
    required this.onTap,
  });

  final AnvSearchableItem<T> item;
  final bool compact;
  final bool selected;
  final bool highlighted;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final AnvColors c = context.anv.colors;
    final double height = compact
        ? AnvComponentGeometry.bottomSheetRowHeight
        : AnvComponentGeometry.selectPanelRowHeight;
    final double padX = compact
        ? AnvComponentGeometry.bottomSheetRowPadX
        : AnvComponentGeometry.selectPanelRowPadX;
    final double check = compact
        ? AnvComponentGeometry.bottomSheetCheck
        : AnvComponentGeometry.selectPanelCheck;

    final Color bg = selected
        ? c.bgSelected
        : (highlighted ? c.bgHover : Colors.transparent);
    final Color ink = selected ? c.navActiveFg : c.textPrimary;

    return Semantics(
      selected: selected,
      button: true,
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          onTap: onTap,
          child: ColoredBox(
            color: bg,
            child: ConstrainedBox(
              constraints: BoxConstraints(minHeight: height),
              child: Padding(
                padding: EdgeInsets.symmetric(horizontal: padX),
                child: Row(
                  children: <Widget>[
                    if (item.leading != null) ...<Widget>[
                      item.leading!,
                      const SizedBox(width: AnvComponentGeometry.menuItemGap),
                    ] else if (item.icon != null) ...<Widget>[
                      Icon(
                        item.icon,
                        size: AnvComponentGeometry.menuIcon,
                        color: ink,
                      ),
                      const SizedBox(width: AnvComponentGeometry.menuItemGap),
                    ],
                    Expanded(
                      child: Text(
                        item.label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: (selected ? AnvType.labelMd : AnvType.bodyMd)
                            .copyWith(color: ink),
                      ),
                    ),
                    if (selected)
                      Icon(Icons.check_rounded, size: check, color: ink),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
