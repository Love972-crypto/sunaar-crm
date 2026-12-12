import 'package:anvatrix_ds/anvatrix_ds.dart';
import 'package:flutter/material.dart';

/// One window of a screen, in a tab strip.
///
/// ## Where the geometry comes from (`D-388`)
///
/// Figma file `bIRI07j8SI8A8AOzCxHGfg`, **Tasks**: strip `288:14456`, active tab
/// `288:14457`, resting tab `288:14459`. The strip is **identical in every
/// band** — `288:14456` (desktop), `289:9228` (desktop dark), `289:13581`
/// (tablet) and `289:14822` (mobile) are the same 42-tall row at gap 4, with the
/// same 10/14/12/14 tab padding. Only what sits *below* it changes.
///
/// ## These are windows, not routes — but the file paints them as navigation
///
/// The active tab takes **`nav/active-fg`** for both its label and its 2.5px
/// underline, and the resting ones take `text/secondary`. That is read off the
/// nodes' own variable bindings rather than matched by eye, and the dark twin
/// `289:9228` binds the same two.
///
/// `label/md` is 14/20 Medium, so a resting tab needs no weight override and the
/// active one does.
///
/// ## Why not Material's `TabBar`
///
/// `TabBar` was close — the screen it replaces had already hand-set
/// `indicatorWeight: 2.5`, 14/w700 and 14/w500 — but every one of those numbers
/// was a literal, and its `labelPadding`, divider and indicator geometry are
/// three separate knobs that no frame governs. This draws the four measurements
/// the frame actually has.
class AnvWindowTabs extends StatelessWidget {
  const AnvWindowTabs({
    super.key,
    required this.tabs,
    required this.selected,
    required this.onSelected,
    this.counts,
  });

  /// The visible label of each window, in the frame's order.
  final List<String> tabs;

  /// One count per tab, or null for a strip that carries none.
  ///
  /// Tasks `288:14456` has no badges; Lead inbox `280:1937` gives all six one
  /// (`D-389`). A null entry inside the list drops just that tab's badge.
  final List<int?>? counts;

  /// Index into [tabs].
  final int selected;

  final ValueChanged<int> onSelected;

  @override
  Widget build(BuildContext context) {
    final AnvColors c = context.anv.colors;
    return DecoratedBox(
      // The strip's own rule, `border/subtle`, runs the full width under every
      // tab — the active tab's 2.5px underline is drawn ON it, not instead of it.
      decoration: BoxDecoration(
        border: Border(
          bottom: BorderSide(
            color: c.borderSubtle,
            width: AnvComponentGeometry.windowTabRule,
          ),
        ),
      ),
      // The strip SCROLLS. At 390 the frame's three labels come to 261 in a 358
      // slot, so it fits — but only just, and a Row cannot give. A fourth window,
      // a longer label or a wider glyph overflows it; the Flutter test font alone
      // takes the same three tabs to 372 and blew the box by 14px.
      //
      // Scrolling is also what this file already does with a strip too wide for
      // its slot: Broadcasts' step strip is named "steps (scrolled to current
      // step)", and the TabBar this replaces was `isScrollable: true`.
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            for (int i = 0; i < tabs.length; i++) ...<Widget>[
              if (i > 0)
                const SizedBox(width: AnvComponentGeometry.windowTabGap),
              _Tab(
                label: tabs[i],
                count: (counts != null && i < counts!.length)
                    ? counts![i]
                    : null,
                active: i == selected,
                onTap: () => onSelected(i),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _Tab extends StatelessWidget {
  const _Tab({
    required this.label,
    required this.active,
    required this.onTap,
    this.count,
  });

  final String label;
  final int? count;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final AnvColors c = context.anv.colors;
    final Color ink = active ? c.navActiveFg : c.textSecondary;
    return Semantics(
      selected: active,
      button: true,
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          onTap: onTap,
          child: DecoratedBox(
            decoration: BoxDecoration(
              border: Border(
                bottom: BorderSide(
                  color: active ? c.navActiveFg : Colors.transparent,
                  width: AnvComponentGeometry.windowTabIndicator,
                ),
              ),
            ),
            child: Padding(
              // The full 10/12, NOT 12 minus the underline. A DecoratedBox
              // border is PAINTED over its child and consumes no layout space,
              // which is the opposite of `AnvFormCard`'s header rule — that one
              // is a real SizedBox child, so there the bottom pad gives a pixel
              // back. Subtracting here made the strip 39.5 instead of 42.
              padding: const EdgeInsets.fromLTRB(
                AnvComponentGeometry.windowTabPadX,
                AnvComponentGeometry.windowTabPadTop,
                AnvComponentGeometry.windowTabPadX,
                AnvComponentGeometry.windowTabPadBottom,
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AnvType.labelMd.copyWith(
                      color: ink,
                      fontWeight: FontWeight.values[
                          ((active
                                      ? AnvComponentGeometry
                                            .windowTabActiveWeight
                                      : AnvComponentGeometry
                                            .windowTabRestWeight) ~/
                                  100) -
                              1],
                    ),
                  ),
                  if (count != null) ...<Widget>[
                    // `280:1940` — the gap is 0. The label and the badge touch;
                    // the badge's own 6 of padding is the only separation, and
                    // both "All" and "Lead" measure that way.
                    const SizedBox(
                      width: AnvComponentGeometry.windowTabCountGap,
                    ),
                    _CountBadge(count!),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// `280:1940` — the count beside a tab's label.
///
/// It does **not** follow the tab. On the active tab the label turns
/// `nav/active-fg` while the badge stays `text/secondary` on `bg/hover`, which
/// is what `280:1944` binds (`D-389`).
class _CountBadge extends StatelessWidget {
  const _CountBadge(this.count);

  final int count;

  @override
  Widget build(BuildContext context) {
    final AnvColors c = context.anv.colors;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: c.bgHover,
        borderRadius: BorderRadius.circular(
          AnvComponentGeometry.windowTabCountRadius,
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: AnvComponentGeometry.windowTabCountPadX,
          vertical: AnvComponentGeometry.windowTabCountPadY,
        ),
        child: Text(
          '$count',
          style: AnvType.caption.copyWith(
            color: c.textSecondary,
            fontWeight: FontWeight.values[
                (AnvComponentGeometry.windowTabCountWeight ~/ 100) - 1],
          ),
        ),
      ),
    );
  }
}
