import 'package:anvatrix_ds/anvatrix_ds.dart';
import 'package:flutter/material.dart';

/// One person on the Team › Employees list, below the data-table band.
///
/// ## Where its geometry comes from (`D-392`)
///
/// Figma file `bIRI07j8SI8A8AOzCxHGfg`, **Team › Employees (list)**. Tablet
/// `121:1998` — row list `121:2171`, card `121:2172`. Mobile `123:2228` — body
/// `600:6909`, row list `600:6928`, card `600:6929`. The two cards are the same
/// composition; only the posting line's height differs, and that is the same
/// sentence wrapping in a narrower card rather than a different rule.
///
/// r12 on `bg/surface` inside a 1px `border/subtle`, pad 16/14, children 8
/// apart: a 16/24 Semi Bold name, a 12/16 `text/tertiary` contact line, a 13/18
/// `text/secondary` posting line, then a footer holding the status chip beside
/// the actions.
///
/// ## The frame draws no avatar
///
/// `121:2172` and `600:6929` each carry exactly four children and none of them
/// is a tile or a circle. The shipped card drew a gradient avatar with a glow;
/// it is an invention of the legacy widget, and legacy widget styling is not an
/// admissible source. Removed rather than kept (`D-392`).
///
/// ## The actions are 40x40 in the frame
///
/// `288:14986` (*Set salary*) and `300:13476` (*Open employee*) are both 40x40
/// at gap 6. The frame gives the CARD real touch targets; it is only the
/// desktop table's ACTION column that is drawn at 56, which is `Q-ACT-2`.
class AnvEmployeeCard extends StatelessWidget {
  const AnvEmployeeCard({
    super.key,
    required this.name,
    required this.contact,
    required this.posting,
    required this.status,
    this.actions = const <Widget>[],
    this.onTap,
  });

  /// `121:2173` — 16/24 Semi Bold on `text/primary`.
  final String name;

  /// `121:2174` — 12/16 Regular on `text/tertiary`. "EMP-04182 · email".
  final String contact;

  /// `121:2175` — 13/18 Regular on `text/secondary`. Role, branch,
  /// designation and shift, joined.
  final String posting;

  /// `121:2069` — a Status chip instance, drawn by the screen.
  final Widget status;

  /// `121:2070` — 40x40 each, 6 apart.
  final List<Widget> actions;

  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final AnvColors c = context.anv.colors;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: c.bgSurface,
        borderRadius: BorderRadius.circular(
          AnvComponentGeometry.employeeCardRadius,
        ),
        border: Border.all(
          color: c.borderSubtle,
          width: AnvComponentGeometry.employeeCardBorderWidth,
        ),
      ),
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(
            AnvComponentGeometry.employeeCardRadius,
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: AnvComponentGeometry.employeeCardPadX,
              vertical: AnvComponentGeometry.employeeCardPadY,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Text(
                  name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AnvType.headingSm.copyWith(color: c.textPrimary),
                ),
                const SizedBox(height: AnvComponentGeometry.employeeCardGap),
                Text(
                  contact,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AnvType.caption.copyWith(color: c.textTertiary),
                ),
                const SizedBox(height: AnvComponentGeometry.employeeCardGap),
                Text(
                  posting,
                  style: AnvType.bodySm.copyWith(color: c.textSecondary),
                ),
                const SizedBox(height: AnvComponentGeometry.employeeCardGap),
                Padding(
                  padding: const EdgeInsets.only(
                    top: AnvComponentGeometry.employeeCardFooterPadTop,
                  ),
                  // `121:2176` is SPACE_BETWEEN with CENTER on the cross axis:
                  // the chip at dx 0 and the actions at dx 668 of 754. An
                  // `Expanded` holding the chip is what reproduces that — a
                  // `Flexible` beside a `Spacer` splits the free space between
                  // the two and leaves the actions stranded mid-row.
                  child: Row(
                    children: <Widget>[
                      Expanded(
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: status,
                        ),
                      ),
                      for (int i = 0; i < actions.length; i++) ...<Widget>[
                        if (i > 0)
                          const SizedBox(
                            width: AnvComponentGeometry.employeeCardActionGap,
                          ),
                        SizedBox(
                          width: AnvComponentGeometry.employeeCardActionSize,
                          height: AnvComponentGeometry.employeeCardActionSize,
                          child: actions[i],
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
