import 'package:anvatrix_crm/pages/app/app_shell.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// Asserts what a page's gutter RENDERS AS, not what its `Padding` widget says.
///
/// Every band test in the W4/W5 adoption reads the keyed `Padding`'s own
/// `.padding` property. That proves the contract getter was called. It does not
/// prove the page is inset by that amount, because an ANCESTOR can add a second
/// gutter that no such assertion can see.
///
/// This is not hypothetical, and it has now been demonstrated twice:
///
///  * Thirteen adopted pages render inside `AttendanceContent`, whose inset
///    defaults to the app-wide 16/24 banded on `Responsive`'s 900 edge — the very
///    scheme the contract replaced. Each switches it off with
///    `horizontalPadding: 0`. A verifier deleted that argument from
///    `movement_settings_page.dart` and the band test still passed **10 of 10**:
///    the page rendered 16 + 16 = 32 on a phone, double the contract, green.
///  * Adversarial verifiers then found the mirror case. The first version of this
///    helper asserted only `rect.right == windowWidth`, so a LEFT-ONLY ancestor
///    inset was still invisible — a page could be pushed 8px right and every
///    assertion would hold.
///
/// So the check compares a page block against [appShellBodyKey] — the rectangle
/// the shell actually gives the page — which pins BOTH edges at once and needs no
/// width arithmetic. When a test hosts a page without the shell, the window is
/// the reference instead.
void expectReachesRightEdge(
  WidgetTester tester,
  Key key,
  double windowWidth, {
  String? reason,
}) {
  final Finder finder = find.byKey(key);
  expect(
    finder,
    findsOneWidget,
    reason: 'the keyed block must be on screen before it is measured',
  );
  final Rect block = tester.getRect(finder);

  final Finder shell = find.byKey(appShellBodyKey);
  final Rect area = shell.evaluate().isEmpty
      ? Rect.fromLTWH(0, block.top, windowWidth, block.height)
      : tester.getRect(shell);

  expect(
    block.right,
    area.right,
    reason:
        reason ??
        'the keyed block ends at x=${block.right} where the page area ends at '
            'x=${area.right}, so an ancestor is adding '
            '${area.right - block.right}px of inset on the right. The padding '
            'this block declares is therefore not the inset the user sees. For a '
            'page inside AttendanceContent this usually means '
            '`horizontalPadding: 0` was dropped.',
  );
  expect(
    block.left,
    area.left,
    reason:
        reason ??
        'the keyed block starts at x=${block.left} where the page area starts '
            'at x=${area.left}, so an ancestor is adding '
            '${block.left - area.left}px of inset on the left. A right-edge '
            'check alone would not see this.',
  );
}

/// For a block that sits inside a legitimate max-width cap, where spanning the
/// page area is not expected: assert its left edge matches a reference widget
/// that shares its ancestry, so an ancestor inset applied to one and not the
/// other is still caught.
void expectNoAncestorGutter(
  WidgetTester tester,
  Key key,
  Key referenceKey, {
  String? reason,
}) {
  final Rect block = tester.getRect(find.byKey(key));
  final Rect reference = tester.getRect(find.byKey(referenceKey));
  expect(
    block.left,
    reference.left,
    reason:
        reason ??
        'the keyed block starts ${block.left - reference.left}px further in '
            'than its reference, so an ancestor is adding an inset to one and '
            'not the other',
  );
}
