import 'generated/breakpoints.g.dart';

/// Which contract band a width falls in.
///
/// The bands come from the design contract and are **not** the same thresholds
/// as the application's existing `ResponsiveBreakpoints` or
/// `core/responsive.dart`. At 500px the app says tablet and the contract says
/// mobile; at 950px the app says desktop and the contract says tablet. Mixing
/// the two vocabularies inside one screen produces a layout that is neither.
/// Tracked as Q-010.
/// The band containing [width]. Never null: the narrowest band starts at its
/// declared minimum and anything below it still belongs there, and the widest
/// band has no upper edge.
AnvBand anvBandFor(double width) {
  // Take the WIDEST band whose minimum the width has reached, rather than the
  // first band that claims to contain it. `AnvBreakpoints.all` is ordered
  // narrowest-first, so the last match wins.
  //
  // The previous version asked each band `contains(width)` and fell back to the
  // narrowest when none matched. Because the bands' upper edges were inclusive
  // integers, nothing matched a fractional width between two bands — and the
  // fallback then returned MOBILE. A 1023.5px window, which a fractional
  // devicePixelRatio produces routinely, was handed the phone layout.
  AnvBand? widest;
  for (final AnvBand band in AnvBreakpoints.all) {
    if (width >= band.min) widest = band;
  }
  // Below the narrowest declared minimum. A 280px device is still a phone, so
  // it gets the phone layout rather than an error.
  return widest ?? AnvBreakpoints.all.first;
}
