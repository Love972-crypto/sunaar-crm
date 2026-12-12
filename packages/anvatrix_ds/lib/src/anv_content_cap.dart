import 'package:flutter/widgets.dart';

import 'breakpoint.dart';
import 'generated/breakpoints.g.dart';

/// Stops content growing past the band's declared `contentMax`, centring it in
/// whatever width is left over.
///
/// ## Why this exists as an opt-in widget and not a change to the app shell
///
/// The desktop band runs to any width, but it is **designed** at 1280 with a
/// 32px margin, and `contentMax` says the content stops growing at 1440. Before
/// 28-Aug-2026 a fourth `wide` band claimed 1440+ instead; it had zero frames,
/// so it was removed and the cap moved inside the desktop band where it
/// belongs (Q-009, D-016).
///
/// The running app has never honoured that cap. `Responsive.isLarge` and the
/// `4K` breakpoint registered in `main.dart` are both declared and **never
/// read** — verified 28-Aug-2026 — so on a 2560px monitor every legacy screen
/// stretches edge to edge. `core/responsive.dart` even documents a cap that
/// does not exist.
///
/// Wrapping the whole shell in this would silently re-lay-out roughly 300
/// screens that no wave has rebuilt yet, which is a visual change no frame
/// approves. So a screen opts in as it is rebuilt, the same way [AnvTheme]
/// scopes the contract to one subtree. When the last wave lands, this moves up
/// to the shell and the opt-in disappears.
class AnvContentCap extends StatelessWidget {
  const AnvContentCap({required this.child, this.band, super.key});

  final Widget child;

  /// The band to take the cap from. Defaults to the band the current width
  /// falls in, which is what a screen wants; pass one explicitly only when
  /// laying out into a box that is not the window.
  final AnvBand? band;

  @override
  Widget build(BuildContext context) {
    final AnvBand b = band ?? anvBandFor(MediaQuery.sizeOf(context).width);
    final double? cap = b.contentMax;
    // Bands below desktop declare no cap: a phone or tablet is never wider
    // than the width it was designed at, so constraining would only ever be a
    // no-op that costs a layout pass.
    if (cap == null) return child;
    // topCenter, NOT the bare `Align()` default of Alignment.center: centring on
    // both axes would also centre the page content VERTICALLY inside whatever
    // height it is given, so a short page would float in the middle of the
    // window instead of starting at the top. Horizontal centring is the whole
    // job here.
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: cap),
        child: child,
      ),
    );
  }
}
