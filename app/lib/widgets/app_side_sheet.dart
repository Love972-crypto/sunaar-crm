import 'package:flutter/material.dart';

import '../core/hrms_clay.dart';
import '../core/theme.dart';

/// Opens [child] as a right-anchored modal side-sheet over the current page and
/// resolves with whatever the sheet pops with — mirroring the old
/// `context.push<T>()` / `Navigator.pop(result)` contract. Returns `null` when
/// dismissed via ESC, scrim tap, system back, or the header close button.
///
/// Built on `showGeneralDialog`, so it's a real route: typed `Future<T?>`,
/// automatic barrier + scrim, browser/Android back, and focus trapping all come
/// for free. The panel paints its own white `Scaffold`, so the hosted page's
/// text fields and snackbars work normally.
Future<T?> showAppSideSheet<T>(
  BuildContext context, {
  required Widget child,
  bool dismissible = true,
  bool forceClay = false,
  // The scrim behind the panel. Pass `Colors.transparent` for a NESTED sheet
  // (e.g. Edit opened over Detail) so two scrims don't stack into a murky
  // double-dim — the underlying sheet's own scrim already dims the page.
  Color barrierColor = AppColors.scrim,
}) {
  // `showGeneralDialog` builds under the root Navigator rather than the
  // caller's inherited-theme chain. Capture it now so opt-in themes such as
  // HrmsClayScope reach both the host chrome and the supplied page.
  final host = _AppSideSheetHost(child: child);
  final routeChild = InheritedTheme.captureAll(
    context,
    forceClay ? HrmsClayScope(child: host) : host,
  );
  return showGeneralDialog<T>(
    context: context,
    barrierDismissible: dismissible,
    barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
    barrierColor: barrierColor,
    transitionDuration: AppDuration.sheet,
    useRootNavigator: true,
    pageBuilder: (ctx, a1, a2) => routeChild,
    transitionBuilder: (ctx, animation, secondary, sheet) {
      final curved = CurvedAnimation(
        parent: animation,
        curve: AppCurve.standard, // ease-out-cubic in
        reverseCurve: AppCurve.exit, // ease-in-cubic out (snappier close)
      );
      // SLIDE ONLY — the panel is opaque, so a FadeTransition on it would make it
      // half-transparent mid-travel (the page + scrim bleed through → a "ghost"
      // panel hanging off the right). The scrim fades on its own via barrierColor.
      return Align(
        alignment: Alignment.centerRight,
        child: SlideTransition(
          position: Tween<Offset>(
            begin: const Offset(1, 0),
            end: Offset.zero,
          ).animate(curved),
          child: sheet,
        ),
      );
    },
  );
}

/// Standard compact scaffold for content hosted by [showAppSideSheet].
///
/// The API deliberately owns only the shared sheet chrome. Callers keep full
/// control of scrolling, safe areas, forms, and footer behavior through [body]
/// and [bottomNavigationBar]. Outside [HrmsClayScope] it matches the existing
/// flat sheet AppBar/canvas treatment.
class AppSideSheetScaffold extends StatefulWidget {
  const AppSideSheetScaffold({
    super.key,
    required this.title,
    required this.body,
    required this.onClose,
    this.actions,
    this.bottomNavigationBar,
    this.resizeToAvoidBottomInset = true,
  });

  final String title;
  final Widget body;
  final VoidCallback onClose;
  final List<Widget>? actions;
  final Widget? bottomNavigationBar;
  final bool resizeToAvoidBottomInset;

  @override
  State<AppSideSheetScaffold> createState() => _AppSideSheetScaffoldState();
}

class _AppSideSheetScaffoldState extends State<AppSideSheetScaffold>
    with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeMetrics() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final title = widget.title;
    final body = widget.body;
    final onClose = widget.onClose;
    final actions = widget.actions;
    final bottomNavigationBar = widget.bottomNavigationBar;
    final resizeToAvoidBottomInset = widget.resizeToAvoidBottomInset;
    final colors = context.colors;
    final clayEnabled = context.isHrmsClay;
    final clay = context.hrmsClay;
    final media = MediaQuery.of(context);
    final view = View.of(context);
    final rawViewInset = view.viewInsets.bottom / view.devicePixelRatio;
    final effectiveBottomInset = media.viewInsets.bottom > rawViewInset
        ? media.viewInsets.bottom
        : rawViewInset;
    final keyboardInset = resizeToAvoidBottomInset ? effectiveBottomInset : 0.0;
    return AnimatedPadding(
      duration: const Duration(milliseconds: 180),
      curve: AppCurve.standard,
      padding: EdgeInsets.only(bottom: keyboardInset),
      child: MediaQuery(
        // The outer padding has already resized the complete sheet, including
        // its pinned footer. Clearing the inset here prevents Scaffold from
        // shrinking the body a second time on routes whose MediaQuery does
        // receive the platform IME inset.
        data: resizeToAvoidBottomInset
            ? media.copyWith(viewInsets: EdgeInsets.zero)
            : media,
        child: Scaffold(
          resizeToAvoidBottomInset: resizeToAvoidBottomInset,
          backgroundColor: clayEnabled ? clay.bodyMiddle : colors.canvas,
          appBar: AppBar(
            automaticallyImplyLeading: false,
            backgroundColor: clayEnabled ? clay.porcelain : colors.surface,
            surfaceTintColor: Colors.transparent,
            elevation: 0,
            shape: Border(
              bottom: BorderSide(
                color: clayEnabled ? clay.border : colors.border,
              ),
            ),
            iconTheme: IconThemeData(color: colors.textPrimary),
            leading: IconButton(
              tooltip: 'Close',
              icon: const Icon(Icons.close_rounded),
              onPressed: onClose,
            ),
            title: Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: colors.textPrimary,
                fontSize: 16,
                fontWeight: FontWeight.w700,
              ),
            ),
            actions: actions,
          ),
          body: clayEnabled
              ? DecoratedBox(
                  decoration: BoxDecoration(gradient: clay.bodyGradient),
                  child: body,
                )
              : body,
          bottomNavigationBar: bottomNavigationBar,
        ),
      ),
    );
  }
}

/// The sized, right-anchored panel that hosts the sheet [child]. Full-width on
/// mobile/tablet (<=900, where the app uses bottom navigation), a clamped panel
/// on desktop.
class _AppSideSheetHost extends StatelessWidget {
  const _AppSideSheetHost({required this.child});

  final Widget child;

  // Must equal AppShell's wide breakpoint so the sheet goes full-width exactly
  // when the nav becomes a drawer.
  static const double _wide = 900;

  double _sheetWidth(BuildContext ctx) {
    final w = MediaQuery.sizeOf(ctx).width;
    if (w <= _wide) return w; // mobile / tablet: full width
    final target = (w * 0.42).clamp(480.0, 560.0);
    return target > w - 32 ? w - 32 : target; // never exceed viewport − 32
  }

  @override
  Widget build(BuildContext context) {
    final width = _sheetWidth(context);
    final clayEnabled = context.isHrmsClay;
    return Align(
      alignment: Alignment.centerRight,
      child: SizedBox(
        key: const ValueKey('app-side-sheet-host'),
        width: width,
        height: double.infinity,
        child: Material(
          color: clayEnabled
              ? context.hrmsClay.porcelain
              : context.colors.canvas,
          elevation: 0,
          child: DecoratedBox(
            decoration: clayEnabled
                ? context.hrmsClay.raisedDecoration(radius: 0)
                : BoxDecoration(
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(alpha: 0.18),
                        blurRadius: 24,
                        offset: const Offset(-8, 0),
                      ),
                    ],
                  ),
            child: child,
          ),
        ),
      ),
    );
  }
}

/// Opens [child] as a compact, CENTERED modal dialog that shrink-wraps its
/// content — the right host for small forms (a few fields) where a full-height
/// side-sheet would leave most of the panel empty. Same typed `Future<T?>` +
/// route semantics as [showAppSideSheet]: resolves with whatever the dialog pops
/// with, or `null` when dismissed via ESC / scrim tap / system back / close.
Future<T?> showAppFormDialog<T>(
  BuildContext context, {
  required Widget child,
  bool dismissible = true,
  Color barrierColor = AppColors.scrim,
}) {
  final routeChild = InheritedTheme.captureAll(
    context,
    _AppFormDialogHost(child: child),
  );
  return showGeneralDialog<T>(
    context: context,
    barrierDismissible: dismissible,
    barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
    barrierColor: barrierColor,
    transitionDuration: AppDuration.sheet,
    useRootNavigator: true,
    pageBuilder: (ctx, a1, a2) => routeChild,
    transitionBuilder: (ctx, animation, secondary, dialog) {
      final curved = CurvedAnimation(
        parent: animation,
        curve: AppCurve.standard, // ease-out-cubic in
        reverseCurve: AppCurve.exit, // ease-in-cubic out
      );
      // Fade + a subtle scale-up — the standard "dialog" entrance.
      return FadeTransition(
        opacity: curved,
        child: ScaleTransition(
          scale: Tween<double>(begin: 0.96, end: 1).animate(curved),
          child: dialog,
        ),
      );
    },
  );
}

/// The centered, content-height card that hosts the form [child]. Clamped to 480
/// wide; on a narrow phone it anchors to the bottom like a sheet. Never taller
/// than the viewport — the form body scrolls inside if it ever overflows.
class _AppFormDialogHost extends StatefulWidget {
  const _AppFormDialogHost({required this.child});

  final Widget child;

  @override
  State<_AppFormDialogHost> createState() => _AppFormDialogHostState();
}

class _AppFormDialogHostState extends State<_AppFormDialogHost>
    with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeMetrics() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final view = View.of(context);
    final rawViewInset = view.viewInsets.bottom / view.devicePixelRatio;
    final keyboardInset = media.viewInsets.bottom > rawViewInset
        ? media.viewInsets.bottom
        : rawViewInset;
    final size = media.size;
    final compact = size.width < 560;
    return AnimatedPadding(
      duration: const Duration(milliseconds: 180),
      curve: AppCurve.standard,
      padding: EdgeInsets.only(bottom: keyboardInset),
      child: SafeArea(
        child: LayoutBuilder(
          builder: (context, constraints) {
            final margin = compact ? AppSpacing.sm * 2 : AppSpacing.xl * 2;
            final availableHeight = constraints.maxHeight > margin
                ? constraints.maxHeight - margin
                : constraints.maxHeight;
            return Align(
              alignment: compact ? Alignment.bottomCenter : Alignment.center,
              child: Padding(
                padding: EdgeInsets.all(
                  compact ? AppSpacing.sm : AppSpacing.xl,
                ),
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    maxWidth: 480,
                    maxHeight: availableHeight,
                  ),
                  child: Container(
                    decoration: context.isHrmsClay
                        ? context.hrmsClay.raisedDecoration()
                        : BoxDecoration(
                            color: context.colors.surface,
                            borderRadius: BorderRadius.circular(AppRadius.lg),
                            boxShadow: [
                              BoxShadow(
                                color: Colors.black.withValues(alpha: 0.22),
                                blurRadius: 32,
                                offset: const Offset(0, 12),
                              ),
                            ],
                          ),
                    clipBehavior: Clip.antiAlias,
                    child: Material(
                      type: MaterialType.transparency,
                      child: widget.child,
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}
