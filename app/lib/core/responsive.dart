import 'package:anvatrix_ds/anvatrix_ds.dart';
import 'package:flutter/widgets.dart';

/// One shared source of truth for responsive layout decisions across the
/// authenticated app.
///
/// Before this, every page rolled its own `MediaQuery.sizeOf(context).width`
/// comparison with a different magic number (600 here, 900 there, 980 in
/// settings). That drift is exactly what made some screens collapse to a single
/// column at the wrong width. This helper centralises the thresholds so a phone,
/// a tablet and a desktop window always agree on what "mobile" means.
///
/// The breakpoints mirror the named ones registered in `main.dart`
/// (`ResponsiveBreakpoints`): MOBILE ≤480 · TABLET 481–900 · DESKTOP 901–1440 ·
/// 4K 1441+.
class Responsive {
  Responsive._();

  /// Upper bound (inclusive) of a phone in portrait.
  static const double mobile = 480;

  /// Upper bound of a tablet / the rail-vs-bottom-nav switch. At or below this
  /// the app uses the mobile bottom nav and single-column layouts; above it the
  /// desktop left rail and multi-column layouts kick in. Matches the historic
  /// `AppShell._wideBreakpoint`.
  static const double tablet = 900;

  /// Upper bound of a normal desktop window; beyond this is "large / 4K".
  ///
  /// This used to claim that content "gets an extra max-width cap" past this
  /// width. It does not, and never did: [isLarge] and the `4K` breakpoint
  /// registered in `main.dart` are both declared and never read, so a 2560px
  /// window stretches every screen edge to edge. Verified 28-Aug-2026.
  ///
  /// The design contract does specify the cap — `AnvBreakpoints.desktop
  /// .contentMax` is 1440 — and `AnvContentCap` applies it. Screens opt in as
  /// their wave rebuilds them rather than all at once, because applying it
  /// shell-wide would re-lay-out screens no frame has approved yet (D-016).
  static const double desktop = 1440;

  /// Minimum width for an operational data table. Tablets and smaller windows
  /// keep the compact card/expandable representation; laptops and desktops use
  /// the atomic table representation with attached controls and pagination.
  static const double dataTable = 1024;

  /// The point below which forms/headers should stack to a single column and
  /// secondary actions move into an overflow menu — a roomy phone or a split
  /// window. Distinct from [mobile] because a 560–600px window still wants the
  /// compact, one-column treatment.
  static const double compact = 600;
}

/// Which bucket the current screen falls into.
enum ScreenSize { mobile, tablet, desktop, large }

/// Ergonomic responsive queries on [BuildContext]. Use these instead of raw
/// `MediaQuery` width math so every screen agrees on the thresholds.
extension ResponsiveContext on BuildContext {
  /// Logical screen width in px. Uses `sizeOf` so a widget only rebuilds on a
  /// size change, not on every `MediaQuery` change (keyboard, padding, …).
  double get screenWidth => MediaQuery.sizeOf(this).width;

  /// Logical screen height in px.
  double get screenHeight => MediaQuery.sizeOf(this).height;

  ScreenSize get screenSize {
    final w = screenWidth;
    if (w <= Responsive.mobile) return ScreenSize.mobile;
    if (w <= Responsive.tablet) return ScreenSize.tablet;
    if (w <= Responsive.desktop) return ScreenSize.desktop;
    return ScreenSize.large;
  }

  /// True on a phone (≤480). Single-column, bottom nav, icon-only secondary actions.
  bool get isMobile => screenWidth <= Responsive.mobile;

  /// True on a tablet-width window (481–900).
  bool get isTablet =>
      screenWidth > Responsive.mobile && screenWidth <= Responsive.tablet;

  /// True from desktop up (>900) — where the left rail and multi-column layouts live.
  bool get isDesktop => screenWidth > Responsive.tablet;

  /// True on a roomy desktop / 4K window (>1440).
  ///
  /// Nothing reads this today. Kept because it is the honest predicate for
  /// "wider than the design contract's content cap"; use `AnvContentCap` to
  /// act on it rather than branching layout here.
  bool get isLarge => screenWidth > Responsive.desktop;

  /// "Mobile UI mode" — true whenever the app is in bottom-nav layout (≤900,
  /// the SAME threshold as [useMobileNav]). At/below this: filters collapse into
  /// the floating Filters button, headers go compact, secondary actions become
  /// icons, forms stack to one column. Deliberately aligned with the nav so a
  /// 600–900px window (which already shows the mobile bottom nav) gets the exact
  /// same mobile treatment as a phone — never a mobile nav with inline filters.
  bool get isCompact => screenWidth <= Responsive.tablet;

  /// The app uses the mobile bottom nav (and hides the desktop rail) at/below
  /// the tablet breakpoint. The single switch every chrome decision keys off.
  bool get useMobileNav => screenWidth <= Responsive.tablet;

  /// Large-screen data mode. This is intentionally independent from the
  /// rail/bottom-nav switch: 901-1023px windows have the rail but still use the
  /// overflow-safe card representation.
  bool get useDataTable => screenWidth >= Responsive.dataTable;

  /// Card/expandable data mode below the table boundary. Pages that have a
  /// desktop data table use this for their single floating filter owner so the
  /// same filters remain available at 901â€“1023px as well as on phones/tablets.
  bool get useCompactDataFilters => !useDataTable;

  /// Pick a value per breakpoint. Falls back down the chain when a tier is
  /// omitted: `large → desktop → tablet → mobile`.
  ///
  /// ```dart
  /// final cols = context.responsive(mobile: 1, tablet: 2, desktop: 4);
  /// ```
  T responsive<T>({required T mobile, T? tablet, T? desktop, T? large}) {
    switch (screenSize) {
      case ScreenSize.large:
        return large ?? desktop ?? tablet ?? mobile;
      case ScreenSize.desktop:
        return desktop ?? tablet ?? mobile;
      case ScreenSize.tablet:
        return tablet ?? mobile;
      case ScreenSize.mobile:
        return mobile;
    }
  }

  // ── Page-header density helpers ───────────────────────────────────────────
  // The big title + subtitle + action block was eating too much vertical space
  // on phones. These give every page ONE compact, consistent header treatment:
  // tight padding + a smaller title on mobile; the page-describing subtitle is
  // hidden on mobile (use [showHeaderSubtitle]).

  /// Compact page-header insets — tight whenever the mobile nav is active,
  /// roomier on desktop. Keyed off [useMobileNav] (≤900) so the header is compact
  /// on the same screens that show the bottom nav.
  EdgeInsets get pageHeaderPadding => useMobileNav
      ? const EdgeInsets.fromLTRB(16, 12, 16, 8)
      : const EdgeInsets.fromLTRB(24, 22, 24, 12);

  /// The Team registries' own body gutter — Branches, Departments and
  /// Designations — read from the contract rather than from `pageHeaderPadding`
  /// (`CF-003`).
  ///
  /// Their frames put the page header, the control band and the table shell at
  /// the SAME inset: `600:20065` / `600:20270` / `4034:183` pad 28 on desktop,
  /// `66:1658` / `66:1724` / `4036:802` pad 24 on tablet, and `600:6793` pads
  /// 16 on mobile. The app used to give the header 24 (or 16 under the
  /// mobile-nav switch at 900) and give the table nothing at all, so the column
  /// titles and the page title started at different x on every band.
  ///
  /// Banded by `anvBandFor`, NOT by `Responsive`: the contract's bands are
  /// 320–599 / 600–1023 / 1024+ and `Responsive.tablet` is 900, so the two
  /// disagree between 900 and 1023 — exactly the window where the table has not
  /// appeared yet but the rail has.
  double get registryGutterX => switch (anvBandFor(screenWidth).name) {
    'mobile' => AnvComponentGeometry.registryBodyPadXMobile,
    'tablet' => AnvComponentGeometry.registryBodyPadXTablet,
    _ => AnvComponentGeometry.registryBodyPadXDesktop,
  };

  double get registryPadY => switch (anvBandFor(screenWidth).name) {
    'mobile' => AnvComponentGeometry.registryBodyPadYMobile,
    'tablet' => AnvComponentGeometry.registryBodyPadYTablet,
    _ => AnvComponentGeometry.registryBodyPadYDesktop,
  };

  /// The gap BETWEEN the body's sections — header, control band, table.
  double get registryGap => anvBandFor(screenWidth).name == 'mobile'
      ? AnvComponentGeometry.registryBodyGapMobile
      : AnvComponentGeometry.registryBodyGap;

  /// What a registry page header is padded by: the gutter on both sides, the
  /// body's own top pad above it, and the body's section gap below it.
  EdgeInsets get registryHeaderPadding => EdgeInsets.fromLTRB(
    registryGutterX,
    registryPadY,
    registryGutterX,
    registryGap,
  );

  /// What sits under that header — the table on the data-table band, the card
  /// list below it. The header already spent the top pad, so this starts at 0.
  EdgeInsets get registryBodyPadding =>
      EdgeInsets.fromLTRB(registryGutterX, 0, registryGutterX, registryPadY);

  // ── G4: Employee 360 and New employee (`D-399`) ──────────────────────────
  //
  // Both screens used `isCompact ? 16 : 24`, a TWO-way switch on `Responsive`
  // whose boundary is 900. The contract's bands are 320-599 / 600-1023 / 1024+,
  // so a 1000px window - a half-screen desktop browser, a landscape tablet -
  // took the phone's 16 where the frame asks for 20. Banded by `anvBandFor`,
  // like every other adopted body.

  /// Employee 360's record body: `23:347` desktop, `28:753` mobile. There is no
  /// tablet frame for this screen; 20 is the house gutter every other adopted
  /// body uses, named in the contract rather than invented here.
  double get employee360GutterX => switch (anvBandFor(screenWidth).name) {
    'mobile' => AnvComponentGeometry.employee360PadXMobile,
    'tablet' => AnvComponentGeometry.employee360PadXTablet,
    _ => AnvComponentGeometry.employee360PadXDesktop,
  };

  bool get _isMobileBand => anvBandFor(screenWidth).name == 'mobile';

  /// `23:347` opens at 20 and closes at 24; `28:753` does both at 16.
  double get employee360PadTop => _isMobileBand
      ? AnvComponentGeometry.employee360PadTopMobile
      : AnvComponentGeometry.employee360PadTopDesktop;

  double get employee360PadBottom => _isMobileBand
      ? AnvComponentGeometry.employee360PadBottomMobile
      : AnvComponentGeometry.employee360PadBottomDesktop;

  /// The gap between the record's stacked sections — 16 on the wide bands,
  /// 12 on a phone.
  double get employee360Gap => _isMobileBand
      ? AnvComponentGeometry.employee360GapMobile
      : AnvComponentGeometry.employee360GapDesktop;

  /// New employee's form body: `21:302` desktop, `27:701` mobile.
  double get employeeFormGutterX => switch (anvBandFor(screenWidth).name) {
    'mobile' => AnvComponentGeometry.employeeFormPadXMobile,
    'tablet' => AnvComponentGeometry.employeeFormPadXTablet,
    _ => AnvComponentGeometry.employeeFormPadXDesktop,
  };

  double get employeeFormPadY => _isMobileBand
      ? AnvComponentGeometry.employeeFormPadYMobile
      : AnvComponentGeometry.employeeFormPadYDesktop;

  // ── W3: the call surfaces (`D-400`) ──────────────────────────────────────
  //
  // Call report, Call sync health and Call coaching draw ONE body: 28 / 20 / 16
  // across, 24 / 24 / 16 down, gap 16 / 16 / 12. The pages used a mixture of
  // `pageHeaderPadding` (24, or 16 under the mobile-nav switch at 900), a bare
  // `AppSpacing.xl`, and `useMobileNav ? 16 : 24` - three different answers to
  // one question, none of them the contract's, and every one of them banded on
  // 900 rather than on the contract's 600/1024 edges.

  /// The call screens' body gutter: `75:326` / `80:393` / `600:21351` and their
  /// two siblings all pad 28 on desktop, 20 on tablet and 16 on mobile.
  double get callGutterX => switch (anvBandFor(screenWidth).name) {
    'mobile' => AnvComponentGeometry.callPadXMobile,
    'tablet' => AnvComponentGeometry.callPadXTablet,
    _ => AnvComponentGeometry.callPadXDesktop,
  };

  /// 24 on the wide bands, 16 on a phone.
  double get callPadY => _isMobileBand
      ? AnvComponentGeometry.callPadYMobile
      : AnvComponentGeometry.callPadYDesktop;

  /// The gap between the body's sections — header, stats, chart, table.
  double get callGap => _isMobileBand
      ? AnvComponentGeometry.callGapMobile
      : AnvComponentGeometry.callGapDesktop;

  /// The page header: the gutter on both sides, the body's top pad above it,
  /// and the body's section gap below it — the registry shape (`D-390`).
  EdgeInsets get callHeaderPadding =>
      EdgeInsets.fromLTRB(callGutterX, callPadY, callGutterX, callGap);

  /// What sits under that header. The header already spent the top pad.
  EdgeInsets get callBodyPadding =>
      EdgeInsets.fromLTRB(callGutterX, 0, callGutterX, callPadY);

  // ── W4: Workforce and the personal Today screens (`D-401`) ───────────────
  //
  // NOTE THE TABLET NUMBER. `workforceGutterX` is 28 on tablet where
  // `callGutterX` is 20 — both measured, and the difference is real: a W3 tablet
  // pads its `body` 20 inside an unpadded `Content`, a W4 tablet pads `Content`
  // itself 28 and has no `body` node. Copying W3's getter here would be wrong by
  // eight pixels on every tablet in the wave.

  /// The Workforce team surfaces' body gutter — sixteen frames, one number per
  /// band: 28 / 28 / 16.
  double get workforceGutterX => switch (anvBandFor(screenWidth).name) {
    'mobile' => AnvComponentGeometry.workforcePadXMobile,
    'tablet' => AnvComponentGeometry.workforcePadXTablet,
    _ => AnvComponentGeometry.workforcePadXDesktop,
  };

  double get workforcePadY => _isMobileBand
      ? AnvComponentGeometry.workforcePadYMobile
      : AnvComponentGeometry.workforcePadYDesktop;

  double get workforceGap => _isMobileBand
      ? AnvComponentGeometry.workforceGapMobile
      : AnvComponentGeometry.workforceGapDesktop;

  EdgeInsets get workforceHeaderPadding => EdgeInsets.fromLTRB(
    workforceGutterX,
    workforcePadY,
    workforceGutterX,
    workforceGap,
  );

  /// What sits under that header — the header already spent the top pad.
  EdgeInsets get workforceBodyPadding =>
      EdgeInsets.fromLTRB(workforceGutterX, 0, workforceGutterX, workforcePadY);

  /// Page title font size — smaller whenever the mobile nav is active so the
  /// header doesn't dominate a phone or a narrow tablet/split window.
  /// Authenticated-app typography is deliberately compact. Page-body text is
  /// capped at 16px while retaining a breakpoint-based distinction between
  /// narrow phones, compact layouts and wide screens.
  double get pageTitleSize {
    if (screenWidth <= 359) return 14.5;
    if (useMobileNav) return 15;
    return 16;
  }

  /// Section/dialog titles inside authenticated page bodies.
  double get sectionTitleSize => screenWidth <= 359 ? 14 : 15;

  /// Prominent operational values (KPI numbers, money totals, timers).
  double get prominentValueSize => screenWidth <= 359 ? 15 : 16;

  /// Always false. Per product direction the descriptive page subtitle/tagline
  /// (e.g. "Calls, agents and trends for the selected period.") is removed on
  /// EVERY screen size — phone, tablet, landscape and desktop — and on every
  /// page. It only costs vertical space. Pages gate their subtitle on this, so
  /// the line never renders anywhere.
  bool get showHeaderSubtitle => false;
}
