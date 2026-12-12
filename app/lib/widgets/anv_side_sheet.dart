import 'package:anvatrix_ds/anvatrix_ds.dart';
import 'package:flutter/material.dart';

/// The side sheet — a **Drawer** at and above the tablet band, a **bottom
/// sheet** below it.
///
/// Measured 9-Sep-2026 (`D-370`) from Figma file `bIRI07j8SI8A8AOzCxHGfg`:
/// **Drawer** `36:74` and **Bottom sheet (mobile)** `34:92`.
///
/// ## The band switch is the point of this rebuild
///
/// `showAppSideSheet` is a **right-anchored side panel at every width**. Below
/// 900 it goes edge to edge, but it still slides in horizontally, is still
/// full-height, and still wears the same chrome. It knows nothing about the
/// contract's bands — `anvBandFor`, `AnvBreakpoints` and `AnvBand` appear
/// nowhere in it — and its only width constant, 900, is not a band edge at all
/// (the tablet band runs 600–1023).
///
/// Drawer `36:74` says otherwise in its own description:
///
/// > *"Side drawer — for work that needs room but must keep the screen behind
/// > it visible and in context… Focus is trapped, Escape closes, focus returns
/// > to the trigger. **Below the tablet band it becomes the Bottom sheet.**"*
///
/// The owner ruled for the design system when a governed description and a
/// shipped widget disagree about presentation (`D-240`). This is the second
/// place that ruling reaches code, after [AnvSearchableSelect].
///
/// ## Focus is trapped here, and it was not before
///
/// The description says *"focus is trapped"*. `showGeneralDialog` never passes
/// `traversalEdgeBehavior`, so it falls back to
/// `TraversalEdgeBehavior.parentScope` — Tab at the last control hands focus
/// **out of the sheet** instead of looping. Material's own `DialogRoute` asks
/// for `closedLoop`; the legacy opener does not, and nothing in `app/lib`
/// overrides it. These routes ask for it explicitly.
///
/// ## What it deliberately does not carry
///
/// `barrierColor` is gone: 0 of the 50 dialog call sites pass one, and the one
/// real use — a nested sheet suppressing a second scrim — is now [nested],
/// which says what it means instead of encoding it as a colour. `forceClay` is
/// not carried either: it opts a subtree into the legacy clay scope, which an
/// adopted screen must not do.

/// How wide the drawer is allowed to be. The frame is drawn at 420; a real
/// viewport may be narrower, and the sheet must never exceed it.
double _drawerWidth(double screenWidth) {
  const double designed = AnvComponentGeometry.drawerWidth;
  final double room = screenWidth - AnvSpace.s400;
  return room < designed ? room : designed;
}

/// Opens [child] as a drawer, or as a bottom sheet below the tablet band.
///
/// Returns whatever the child pops, or null when it is dismissed. Every call
/// site declares a type argument, so the typed result is part of the contract
/// rather than a convenience.
Future<T?> showAnvSideSheet<T>(
  BuildContext context, {
  required Widget child,
  bool dismissible = true,
  bool nested = false,
}) {
  final bool compact =
      anvBandFor(MediaQuery.sizeOf(context).width).name == 'mobile';
  final AnvColors colors = context.anv.colors;
  // A nested sheet suppresses its own scrim so two do not stack — the barrier
  // still blocks and still dismisses, it just does not paint.
  final Color barrier = nested
      ? const Color(0x00000000)
      : colors.bgInverse.withValues(alpha: 0.45);

  if (compact) {
    return showModalBottomSheet<T>(
      context: context,
      isScrollControlled: true,
      isDismissible: dismissible,
      enableDrag: dismissible,
      useRootNavigator: true,
      backgroundColor: const Color(0x00000000),
      barrierColor: barrier,
      builder: (BuildContext sheetContext) =>
          AnvTheme(child: _BottomSheetShell(child: child)),
    );
  }

  // RawDialogRoute directly, NOT showGeneralDialog. The helper does not expose
  // `traversalEdgeBehavior`, so it silently takes the navigator default of
  // `parentScope` — which is exactly the leak: Tab at the sheet's last control
  // hands focus to the page behind it. Material's own DialogRoute asks for
  // closedLoop; this asks for it too, because `36:74` says focus is TRAPPED.
  return Navigator.of(context, rootNavigator: true).push<T>(
    RawDialogRoute<T>(
      barrierDismissible: dismissible,
      barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
      barrierColor: barrier,
      transitionDuration: const Duration(milliseconds: 220),
      traversalEdgeBehavior: TraversalEdgeBehavior.closedLoop,
      settings: const RouteSettings(name: 'anv-side-sheet'),
      pageBuilder: (BuildContext _, Animation<double> _, Animation<double> _) =>
          AnvTheme(child: _DrawerShell(child: child)),
      transitionBuilder:
          (
            BuildContext _,
            Animation<double> animation,
            Animation<double> _,
            Widget page,
          ) => SlideTransition(
            position: Tween<Offset>(begin: const Offset(1, 0), end: Offset.zero)
                .animate(
                  CurvedAnimation(
                    parent: animation,
                    curve: Curves.easeOutCubic,
                  ),
                ),
            child: page,
          ),
    ),
  );
}

/// Opens [child] as a centred dialog, or as a bottom sheet below the tablet
/// band.
///
/// A **dialog is not a drawer**, and the frames say which is which by their own
/// geometry: `Sheet — Add department (Desktop 1280)` is **520 wide with radius
/// 16 on all four corners**, while Drawer `36:74` is 420 wide, square, and
/// carries a single border on its left edge because it meets the screen there.
/// A card with four rounded corners is not anchored to anything.
///
/// Both become the same thing below the tablet band — `34:92` says so in the
/// first line of its description: *"what a **Dialog**, Select or Menu becomes
/// below the tablet band"*.
///
/// Use this for a short form or a decision; use [showAnvSideSheet] for work
/// that needs the screen behind it to stay in context.
Future<T?> showAnvDialog<T>(
  BuildContext context, {
  required Widget child,
  bool dismissible = true,
}) {
  final bool compact =
      anvBandFor(MediaQuery.sizeOf(context).width).name == 'mobile';
  final AnvColors colors = context.anv.colors;
  final Color barrier = colors.bgInverse.withValues(alpha: 0.45);

  if (compact) {
    return showModalBottomSheet<T>(
      context: context,
      isScrollControlled: true,
      isDismissible: dismissible,
      enableDrag: dismissible,
      useRootNavigator: true,
      backgroundColor: const Color(0x00000000),
      barrierColor: barrier,
      builder: (BuildContext _) =>
          AnvTheme(child: _BottomSheetShell(child: child)),
    );
  }

  return Navigator.of(context, rootNavigator: true).push<T>(
    RawDialogRoute<T>(
      barrierDismissible: dismissible,
      barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
      barrierColor: barrier,
      transitionDuration: const Duration(milliseconds: 160),
      traversalEdgeBehavior: TraversalEdgeBehavior.closedLoop,
      settings: const RouteSettings(name: 'anv-dialog'),
      pageBuilder: (BuildContext _, Animation<double> _, Animation<double> _) =>
          AnvTheme(child: _DialogShell(child: child)),
      transitionBuilder:
          (
            BuildContext _,
            Animation<double> animation,
            Animation<double> _,
            Widget page,
          ) => FadeTransition(
            opacity: CurvedAnimation(parent: animation, curve: Curves.easeOut),
            child: page,
          ),
    ),
  );
}

/// The dialog's box: a centred card, rounded on every corner, at the width the
/// frames draw — never wider than the viewport allows.
class _DialogShell extends StatelessWidget {
  const _DialogShell({required this.child});
  final Widget child;

  /// `Sheet — Add department (Desktop 1280)` and `… designation` are both 520.
  static const double _width = 520;

  @override
  Widget build(BuildContext context) {
    final AnvColors c = context.anv.colors;
    final Size screen = MediaQuery.sizeOf(context);
    final double w = screen.width - AnvSpace.s400 < _width
        ? screen.width - AnvSpace.s400
        : _width;

    return Center(
      child: FocusScope(
        child: FocusTraversalGroup(
          policy: WidgetOrderTraversalPolicy(),
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: w,
              maxHeight: screen.height - AnvSpace.s500,
            ),
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: c.bgSurfaceRaised,
                borderRadius: BorderRadius.circular(
                  AnvComponentGeometry.dialogRadius,
                ),
                boxShadow: <BoxShadow>[
                  BoxShadow(
                    color: c.bgInverse.withValues(alpha: 0.18),
                    blurRadius: 32,
                    spreadRadius: -8,
                    offset: const Offset(0, 12),
                  ),
                ],
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(
                  AnvComponentGeometry.dialogRadius,
                ),
                child: Material(type: MaterialType.transparency, child: child),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The drawer's own box: right-anchored, full height, one border on its left
/// edge and a shadow cast leftward — all measured, and all wrong if the panel
/// is ever mirrored without re-measuring.
class _DrawerShell extends StatelessWidget {
  const _DrawerShell({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final AnvColors c = context.anv.colors;
    return Align(
      alignment: Alignment.centerRight,
      child: FocusScope(
        // The trap the description asks for.
        child: FocusTraversalGroup(
          policy: WidgetOrderTraversalPolicy(),
          child: SizedBox(
            width: _drawerWidth(MediaQuery.sizeOf(context).width),
            height: double.infinity,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: c.bgSurfaceRaised,
                border: Border(
                  left: BorderSide(
                    color: c.borderSubtle,
                    width: AnvComponentGeometry.dividerThickness,
                  ),
                ),
                boxShadow: <BoxShadow>[
                  BoxShadow(
                    color: c.bgInverse.withValues(alpha: 0.14),
                    blurRadius: AnvComponentGeometry.drawerShadowBlur,
                    spreadRadius: AnvComponentGeometry.drawerShadowSpread,
                    offset: const Offset(AnvComponentGeometry.drawerShadowX, 0),
                  ),
                ],
              ),
              child: Material(type: MaterialType.transparency, child: child),
            ),
          ),
        ),
      ),
    );
  }
}

/// The mobile presentation. Top corners, a grab handle, and bottom padding that
/// clears the home indicator — `34:92`.
class _BottomSheetShell extends StatelessWidget {
  const _BottomSheetShell({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final AnvColors c = context.anv.colors;
    return Padding(
      padding: EdgeInsets.only(top: MediaQuery.paddingOf(context).top),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: c.bgSurfaceRaised,
          borderRadius: const BorderRadius.vertical(
            top: Radius.circular(AnvComponentGeometry.bottomSheetRadiusTop),
          ),
          boxShadow: <BoxShadow>[
            BoxShadow(
              color: c.bgInverse.withValues(alpha: 0.18),
              blurRadius: 24,
              spreadRadius: -4,
              offset: const Offset(0, -6),
            ),
          ],
        ),
        child: FocusScope(
          child: FocusTraversalGroup(
            policy: WidgetOrderTraversalPolicy(),
            child: Material(type: MaterialType.transparency, child: child),
          ),
        ),
      ),
    );
  }
}

/// The chrome inside the sheet: a title with a close, the body, and an optional
/// pinned footer. Both bands share it — only the shell around it changes.
class AnvSideSheetScaffold extends StatelessWidget {
  const AnvSideSheetScaffold({
    super.key,
    required this.title,
    required this.body,
    required this.onClose,
    this.actions,
    this.footer,
  });

  final String title;
  final Widget body;

  /// The sheet never pops itself. Closing is the caller's, which is what lets a
  /// dirty form intercept it and ask before discarding.
  final VoidCallback onClose;

  final List<Widget>? actions;

  /// A pinned action bar, not navigation.
  final Widget? footer;

  @override
  Widget build(BuildContext context) {
    final AnvColors c = context.anv.colors;
    final bool compact =
        anvBandFor(MediaQuery.sizeOf(context).width).name == 'mobile';

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        if (compact)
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
        // Header. The drawer rules a line under it; the sheet does not.
        DecoratedBox(
          decoration: BoxDecoration(
            border: compact
                ? null
                : Border(
                    bottom: BorderSide(
                      color: c.borderSubtle,
                      width: AnvComponentGeometry.dividerThickness,
                    ),
                  ),
          ),
          child: ConstrainedBox(
            constraints: BoxConstraints(
              minHeight: compact ? 0 : AnvComponentGeometry.drawerHeaderHeight,
            ),
            child: Padding(
              padding: EdgeInsets.fromLTRB(
                compact
                    ? AnvComponentGeometry.bottomSheetTitlePadX
                    : AnvComponentGeometry.drawerHeaderPadLeft,
                compact
                    ? AnvComponentGeometry.bottomSheetTitlePadTop
                    : AnvComponentGeometry.drawerHeaderPadY,
                compact
                    ? AnvComponentGeometry.bottomSheetTitlePadX
                    : AnvComponentGeometry.drawerHeaderPadRight,
                compact
                    ? AnvComponentGeometry.bottomSheetTitlePadBottom
                    : AnvComponentGeometry.drawerHeaderPadY,
              ),
              child: Row(
                children: <Widget>[
                  Expanded(
                    child: Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AnvType.headingSm.copyWith(color: c.textPrimary),
                    ),
                  ),
                  ...?actions,
                  IconButton(
                    onPressed: onClose,
                    iconSize: compact
                        ? AnvComponentGeometry.bottomSheetClose
                        : AnvComponentGeometry.drawerClose,
                    icon: const Icon(Icons.close_rounded),
                    color: c.textSecondary,
                    tooltip: 'Close',
                  ),
                ],
              ),
            ),
          ),
        ),
        Flexible(
          child: Padding(
            padding: EdgeInsets.all(
              compact
                  ? AnvComponentGeometry.bottomSheetRowPadX
                  : AnvComponentGeometry.drawerContentPad,
            ),
            child: body,
          ),
        ),
        if (footer != null)
          DecoratedBox(
            decoration: BoxDecoration(
              color: c.bgSurface,
              border: Border(
                top: BorderSide(
                  color: c.borderSubtle,
                  width: AnvComponentGeometry.dividerThickness,
                ),
              ),
            ),
            child: SafeArea(
              top: false,
              child: ConstrainedBox(
                constraints: const BoxConstraints(
                  minHeight: AnvComponentGeometry.drawerFooterHeight,
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: AnvComponentGeometry.drawerFooterPadX,
                    vertical: AnvComponentGeometry.drawerFooterPadY,
                  ),
                  child: footer,
                ),
              ),
            ),
          )
        else if (compact)
          SizedBox(
            height:
                AnvComponentGeometry.bottomSheetBottomInset +
                MediaQuery.paddingOf(context).bottom,
          ),
      ],
    );
  }
}

/// The unsaved-changes guard a dirty form shows before it closes.
///
/// **This is not a drawn component, and it is deliberately not named as one.**
/// Its governed home is `Dialog / Variant=Destructive` `16:33`, which has not
/// been adopted yet; until it is, this is [AnvSideSheetScaffold] assembled at a
/// call site rather than an invented `AnvConfirm` API that would later have to
/// be unpicked. It lives here, beside [showAnvDialog], because that is the
/// opener it is always passed to — a centred card at and above the tablet band
/// and a bottom sheet below it.
///
/// It never pops itself, for the same reason the scaffold does not: both
/// callbacks belong to the form that asked the question.
class AnvDiscardConfirm extends StatelessWidget {
  const AnvDiscardConfirm({
    super.key,
    required this.onKeep,
    required this.onDiscard,
    this.title = 'Discard changes?',
    this.message = 'Your unsaved changes will be lost.',
    this.keepLabel = 'Keep editing',
    this.discardLabel = 'Discard',
  });

  final VoidCallback onKeep;
  final VoidCallback onDiscard;
  final String title;
  final String message;
  final String keepLabel;
  final String discardLabel;

  @override
  Widget build(BuildContext context) {
    final AnvColors c = context.anv.colors;
    return AnvSideSheetScaffold(
      title: title,
      onClose: onKeep,
      body: Text(
        message,
        style: AnvType.bodyMd.copyWith(color: c.textSecondary),
      ),
      footer: Row(
        mainAxisAlignment: MainAxisAlignment.end,
        children: <Widget>[
          TextButton(onPressed: onKeep, child: Text(keepLabel)),
          const SizedBox(width: AnvComponentGeometry.drawerFooterGap),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: c.actionDangerBg,
              foregroundColor: c.actionDangerFg,
            ),
            onPressed: onDiscard,
            child: Text(discardLabel),
          ),
        ],
      ),
    );
  }
}
