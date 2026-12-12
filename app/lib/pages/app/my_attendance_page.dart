import 'package:flutter/material.dart';

import '../../core/responsive.dart';
import '../../widgets/attendance_history_view.dart';
import 'app_shell.dart';

/// The page-level body inset — the W4 workforce body contract (`D-401`),
/// `context.workforceHeaderPadding`. Keyed so the render test can read the
/// resolved gutter at each band edge.
///
/// Figma: My attendance `90:138`, DARK `93:1563` — both at 390, and they are
/// the ONLY frames for this screen. So the mobile row (16 across, 16 down,
/// 12 gap) is the frame-backed one; above 600 the getters give the wave's
/// 28/24/16, which is convention-backed rather than frame-backed. That is
/// deliberately the right answer here: the route really does render on a
/// desktop window inside the nav shell, and a 16px gutter there would sit
/// wrong beside every other adopted screen in the wave.
///
/// The `workforce*` getters are reused rather than a Today-family pair: the
/// Today family's body was measured independently (`todayBody`: pad 16,
/// gap 12) and came out identical to the workforce family's mobile row
/// (16 / 16 / 12), so one getter set serves both instead of two that agree.
const Key myAttendanceBodyKey = ValueKey<String>('my-attendance-body');

/// The employee's own attendance archive — a month calendar + summary. The body is the
/// shared [AttendanceHistoryView] (also embedded on the punch screen's right panel on
/// wide layouts); this page just frames it with the app bar + page wash.
///
/// This standalone page is only ever PUSHED from the phone-width punch screen's history
/// card. On desktop the calendar lives inline on the punch screen, so if the window is
/// widened to desktop we fold this now-redundant page back — the UI adapts on resize
/// instead of leaving the wrong layout open.
class MyAttendancePage extends StatefulWidget {
  const MyAttendancePage({super.key});

  @override
  State<MyAttendancePage> createState() => _MyAttendancePageState();
}

class _MyAttendancePageState extends State<MyAttendancePage> {
  bool _folding = false;

  @override
  Widget build(BuildContext context) {
    // On desktop the punch screen shows this calendar inline, so this now-redundant pushed
    // page folds itself back (the UI adapts on resize). Use the window width (not the AppShell
    // content width, which is inset by the nav rail) so the >=1000 desktop threshold matches
    // the punch screen's own breakpoint exactly.
    if (MediaQuery.sizeOf(context).width >= 1000 && !_folding) {
      final nav = Navigator.of(context);
      if (nav.canPop()) {
        _folding = true;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && nav.canPop()) nav.pop();
        });
      }
    }
    return AppShell(
      activeNav: 'attendance',
      title: 'My attendance',
      showBack: true,
      backFallback: '/app/attendance',
      // This screen carries no in-body header block — the shell owns the title —
      // so the scroll body itself takes the contract's top-of-body inset. The
      // view's own ListView padding is zeroed so the gutter is applied exactly
      // once, here, where it is banded by `anvBandFor` (edges 600 / 1024) rather
      // than by `Responsive` (edge 900). The old value was a flat
      // `EdgeInsets.all(AppSpacing.lg)` — the shared view's default — which gave
      // a phone's 16 on every window, desktop included.
      child: Padding(
        key: myAttendanceBodyKey,
        padding: context.workforceHeaderPadding,
        child: const AttendanceHistoryView(padding: EdgeInsets.zero),
      ),
    );
  }
}
