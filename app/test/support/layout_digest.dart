import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// A readable text snapshot of where a screen actually puts things.
///
/// ## Why this exists
///
/// The band tests pin the contract's numbers precisely — the declared inset, the
/// block's rendered edges, the seam, the content's left edge. Each of those was
/// added because a verifier proved the previous set could not see a real change:
///
///  * `.padding` alone missed an ancestor adding a second gutter (a page rendered
///    16 + 16 = 32 on a phone and passed 10 of 10);
///  * a right-edge check missed a LEFT-only ancestor inset;
///  * both edges missed a spacer put back between the header and the body;
///  * the seam missed a spacer put back INSIDE either block;
///  * and a content left-edge check still missed the top pad, the inter-card
///    gaps, the right edge above 834, and a title pushed 60px in.
///
/// Every round closed one hole and the next round found another, because **an
/// assertion pins one number and a screen has hundreds**. This pins all of them
/// at once.
///
/// ## What it records
///
/// Two things the user can actually perceive, and nothing else:
///
///  * every `Text` on screen — its words and the rectangle they occupy;
///  * every widget carrying a `ValueKey<String>` — its key and rectangle.
///
/// Not the widget tree, not types, not internal structure. A refactor that moves
/// a `Column` inside a `Padding` changes nothing here; moving what the user sees
/// by one pixel changes exactly one line. That is the trade this file is making:
/// it is deliberately blind to implementation and sharp about appearance.
///
/// ## Reading a failure
///
/// The diff is text, so a failure names the widget and the pixels:
///
/// ```
/// - text "Overtime hours"            16.0, 60.0 .. 374.0, 92.0
/// + text "Overtime hours"            76.0, 60.0 .. 374.0, 92.0
/// ```
///
/// ## Regenerating
///
/// `flutter test <file> --update-goldens` rewrites the digest, exactly like an
/// image golden. The same discipline applies: look at the diff before accepting
/// it, and never regenerate to make a red test green without reading what moved.
String describeLayout(WidgetTester tester) {
  final List<String> lines = <String>[];

  for (final Element element in _allElements(tester)) {
    final Widget widget = element.widget;
    final RenderObject? render = element.renderObject;
    if (render is! RenderBox || !render.hasSize) continue;

    String? label;
    if (widget is Text && widget.data != null && widget.data!.trim().isNotEmpty) {
      label = 'text ${_quote(widget.data!)}';
    } else if (widget.key case final ValueKey<String> k) {
      label = 'key  ${_quote(k.value)}';
    }
    if (label == null) continue;

    final Offset topLeft = render.localToGlobal(Offset.zero);
    final Size size = render.size;
    lines.add(
      '${label.padRight(46)} '
      '${_n(topLeft.dx)}, ${_n(topLeft.dy)} .. '
      '${_n(topLeft.dx + size.width)}, ${_n(topLeft.dy + size.height)}',
    );
  }

  // Sorted, so a rebuild that changes traversal order is not a diff. Two
  // identical labels at different places stay distinct because the coordinates
  // are part of the sort key.
  lines.sort();
  return '${lines.join('\n')}\n';
}

/// Compares this frame's layout against `test/goldens/layout/<name>.txt`.
///
/// Pass `--update-goldens` to rewrite it.
void expectLayoutDigest(WidgetTester tester, String name) {
  final String actual = describeLayout(tester);
  final File file = File('test/goldens/layout/$name.txt');

  if (autoUpdateGoldenFiles) {
    file.parent.createSync(recursive: true);
    file.writeAsStringSync(actual);
    return;
  }

  if (!file.existsSync()) {
    fail(
      'No layout digest for "$name". Run this test with --update-goldens once, '
      'READ the generated file to check it describes what the screen should '
      'look like, and commit it.',
    );
  }

  final String expected = file.readAsStringSync().replaceAll('\r\n', '\n');
  if (expected == actual) return;

  fail(
    'The layout of "$name" changed.\n\n${_diff(expected, actual)}\n'
    'If every line above is a change you meant to make, re-run with '
    '--update-goldens. If any line is a surprise, that is the bug.',
  );
}

Iterable<Element> _allElements(WidgetTester tester) {
  final List<Element> found = <Element>[];
  void visit(Element e) {
    found.add(e);
    e.visitChildren(visit);
  }

  tester.binding.rootElement?.visitChildren(visit);
  return found;
}

/// A line-level diff, capped so a wholesale change does not bury the first real
/// difference under four hundred lines of noise.
String _diff(String expected, String actual) {
  final Set<String> before = expected.split('\n').toSet();
  final Set<String> after = actual.split('\n').toSet();
  final List<String> gone = before.difference(after).where((l) => l.isNotEmpty).toList()..sort();
  final List<String> added = after.difference(before).where((l) => l.isNotEmpty).toList()..sort();

  final StringBuffer out = StringBuffer();
  const int cap = 30;
  for (final String l in gone.take(cap)) out.writeln('- $l');
  if (gone.length > cap) out.writeln('  ... and ${gone.length - cap} more removed');
  for (final String l in added.take(cap)) out.writeln('+ $l');
  if (added.length > cap) out.writeln('  ... and ${added.length - cap} more added');
  return out.toString();
}

String _quote(String s) {
  final String one = s.replaceAll('\n', ' ').trim();
  final String cut = one.length > 34 ? '${one.substring(0, 33)}…' : one;
  return '"$cut"';
}

/// Sub-pixel noise is not a layout change; whole pixels are.
String _n(double v) => v.round().toString();
