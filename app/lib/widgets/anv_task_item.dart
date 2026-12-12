import 'package:anvatrix_ds/anvatrix_ds.dart';
import 'package:flutter/material.dart';

/// One task, below the data-table band.
///
/// ## Where the geometry comes from (`D-388`)
///
/// Figma file `bIRI07j8SI8A8AOzCxHGfg`, **Tasks**: tablet `66:1145` (items
/// `66:1191`…, shell `66:1186`) and mobile `65:1060` (items `65:1067` and
/// `65:1094`). Both bands are the same composition — a 24px circle, then a
/// column of title / *"Lead: …"* / meta at gap 4 — and differ in exactly two
/// things: the side padding is **14** on mobile and **16** on tablet, and mobile
/// draws each item as its own card while tablet stacks bare rows inside one
/// shell, each ruled along its bottom.
///
/// ## It is not [AnvRecordRow]
///
/// That component's title is 14/**Medium** and its leading slot is a 22px glyph
/// with no fill and no border. This title is 14/**Semi Bold** and its leading is
/// a 24px **control**: the frames' own note calls it *"the only done control"* —
/// a filled check in success green with the title struck through when done, and
/// a 22px spinner in its place while the toggle is in flight. Different
/// composition, different component.
///
/// ## Overdue
///
/// The frames say *"Overdue is carried by the red, semibold meta line alone"* —
/// there is no chip and no icon below the table band. The colour is
/// `status/danger/fg`, which `D-388` records at length: the light frames bind the
/// FILL token `action/danger/bg` to this text, and in dark that is 3.26:1 on
/// `bg/surface`.
class AnvTaskItem extends StatelessWidget {
  const AnvTaskItem({
    super.key,
    required this.title,
    required this.meta,
    required this.done,
    required this.overdue,
    required this.busy,
    required this.onToggle,
    this.subtitle,
    this.boxed = true,
    this.ruled = false,
  });

  /// `65:1102` — 14/Semi Bold `text/primary`, struck through when [done].
  final String title;

  /// `289:14841` — *"Lead: Meenakshi Sundareswaran"*, 12/Semi Bold
  /// `text/primary`. Omitted entirely when the task has no lead.
  final String? subtitle;

  /// `65:1103` — *"Demo · 29-Aug-2026, 05:30 PM · Created 28-Aug-2026"*. The
  /// card bands spell CREATED out here because the desktop table reaches it by
  /// scrolling right instead (`288:15818`).
  final String meta;

  final bool done;
  final bool overdue;

  /// The toggle is in flight: the circle becomes a 22px spinner and stops
  /// accepting taps.
  final bool busy;

  final VoidCallback onToggle;

  /// Mobile draws a card; tablet draws a bare row inside one shell.
  final bool boxed;

  /// Tablet's rows carry a 1px rule along the bottom.
  final bool ruled;

  @override
  Widget build(BuildContext context) {
    final AnvColors c = context.anv.colors;
    final Color metaColor = overdue && !done
        ? c.statusDangerFg
        : c.textSecondary;

    final Widget row = Padding(
      padding: EdgeInsets.symmetric(
        horizontal: boxed
            ? AnvComponentGeometry.taskItemPadXMobile
            : AnvComponentGeometry.taskItemPadXTablet,
        vertical: AnvComponentGeometry.taskItemPadY,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          _Toggle(done: done, busy: busy, onToggle: onToggle),
          const SizedBox(width: AnvComponentGeometry.taskItemLeadGap),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Text(
                  title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: AnvType.labelMd.copyWith(
                    color: c.textPrimary,
                    fontWeight: _w(AnvComponentGeometry.taskItemTitleWeight),
                    decoration: done ? TextDecoration.lineThrough : null,
                    decorationColor: c.textSecondary,
                  ),
                ),
                if (subtitle != null) ...<Widget>[
                  const SizedBox(
                    height: AnvComponentGeometry.taskItemLineGap,
                  ),
                  Text(
                    subtitle!,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AnvType.caption.copyWith(
                      color: c.textPrimary,
                      fontWeight: _w(
                        AnvComponentGeometry.taskItemSubtitleWeight,
                      ),
                    ),
                  ),
                ],
                if (meta.isNotEmpty) ...<Widget>[
                  const SizedBox(
                    height: AnvComponentGeometry.taskItemLineGap,
                  ),
                  Text(
                    meta,
                    style: AnvType.caption.copyWith(
                      color: metaColor,
                      fontWeight: _w(
                        overdue && !done
                            ? AnvComponentGeometry.taskItemOverdueWeight
                            : AnvComponentGeometry.taskItemMetaWeight,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );

    if (!boxed) {
      if (!ruled) return row;
      return DecoratedBox(
        decoration: BoxDecoration(
          border: Border(
            bottom: BorderSide(
              color: c.borderSubtle,
              width: AnvComponentGeometry.taskRowRule,
            ),
          ),
        ),
        child: row,
      );
    }

    return DecoratedBox(
      decoration: BoxDecoration(
        color: c.bgSurface,
        borderRadius: BorderRadius.circular(
          AnvComponentGeometry.taskItemRadius,
        ),
        border: Border.all(
          color: c.borderSubtle,
          width: AnvComponentGeometry.taskItemBorderWidth,
        ),
      ),
      child: row,
    );
  }
}

/// The shell the tablet band stacks its rows in: one card, rows flush to its
/// sides. `66:1186` — radius 12 on `bg/surface`, a `border/subtle` outline, and
/// no vertical padding, so the first row touches the top edge.
class AnvTaskShell extends StatelessWidget {
  const AnvTaskShell({super.key, required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final AnvColors c = context.anv.colors;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: c.bgSurface,
        borderRadius: BorderRadius.circular(
          AnvComponentGeometry.taskShellRadius,
        ),
        border: Border.all(
          color: c.borderSubtle,
          width: AnvComponentGeometry.taskItemBorderWidth,
        ),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(
          AnvComponentGeometry.taskShellRadius,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: children,
        ),
      ),
    );
  }
}

/// `289:14842` — the circle that is the only done control on these bands.
class _Toggle extends StatelessWidget {
  const _Toggle({
    required this.done,
    required this.busy,
    required this.onToggle,
  });

  final bool done;
  final bool busy;
  final VoidCallback onToggle;

  @override
  Widget build(BuildContext context) {
    final AnvColors c = context.anv.colors;
    if (busy) {
      return const SizedBox(
        width: AnvComponentGeometry.taskItemToggle,
        height: AnvComponentGeometry.taskItemToggle,
        child: Center(
          child: SizedBox(
            width: AnvComponentGeometry.taskItemSpinner,
            height: AnvComponentGeometry.taskItemSpinner,
            child: CircularProgressIndicator(strokeWidth: 2.2),
          ),
        ),
      );
    }
    return Semantics(
      checked: done,
      button: true,
      label: done ? 'Reopen task' : 'Complete task',
      child: GestureDetector(
        onTap: onToggle,
        behavior: HitTestBehavior.opaque,
        child: Icon(
          done ? Icons.check_circle_rounded : Icons.radio_button_unchecked,
          size: AnvComponentGeometry.taskItemToggle,
          color: done ? c.actionSuccessBg : c.textSecondary,
        ),
      ),
    );
  }
}

FontWeight _w(int weight) => FontWeight.values[(weight ~/ 100) - 1];
