import 'dart:math' as math;

import 'package:anvatrix_ds/anvatrix_ds.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

/// G7 — parity / quality checks, as a harness rather than a per-screen habit.
///
/// The programme is about to adopt hundreds of screens. Checking each one by
/// hand is exactly the thing that stops happening under deadline, so the checks
/// live here and every adopted screen runs the same ones.
///
/// Everything here is grounded in **WCAG 2.2 AA** and the design contract. It is
/// deliberately NOT grounded in the legacy rulebooks that
/// `PROHIBITED-UI-SOURCES` bars as design authority — they were deleted at
/// revision c636af6 and are named only in that document.
///
/// What it does **not** cover, stated so nobody reads a pass as more than it is:
/// screen-reader announcement ORDER, focus order, keyboard traversal, motion
/// preferences, and real-device performance. Those need a device or a human.
class G7 {
  const G7._();

  /// The contract band edges, plus the two extremes a real window reaches.
  /// 599/600 and 1023/1024 straddle the boundaries the layout switches at, so a
  /// screen that reflows one pixel early is caught rather than assumed correct.
  static const List<double> widths = <double>[
    320,
    375,
    390,
    599,
    600,
    834,
    1023,
    1024,
    1280,
    1440,
    2560,
  ];

  /// SC 1.4.4 asks for 200% text without loss of content or function.
  static const List<double> textScales = <double>[1.0, 1.3, 2.0];
}

/// One screen's G7 result. Collected rather than thrown so a run reports
/// everything wrong at once instead of the first thing.
class G7Report {
  final List<String> failures = <String>[];
  int checks = 0;

  void check(bool ok, String describe) {
    checks++;
    if (!ok) failures.add(describe);
  }

  bool get passed => failures.isEmpty;

  @override
  String toString() => passed
      ? '$checks checks, all passed'
      : '$checks checks, ${failures.length} FAILED:\n  ${failures.join('\n  ')}';
}

/* ------------------------------------------------------------------ colour */

double _lin(double c) =>
    c <= 0.03928 ? c / 12.92 : math.pow((c + 0.055) / 1.055, 2.4).toDouble();

double _luminance(Color c) =>
    0.2126 * _lin(c.r) + 0.7152 * _lin(c.g) + 0.0722 * _lin(c.b);

double contrastRatio(Color a, Color b) {
  final double x = _luminance(a), y = _luminance(b);
  return (math.max(x, y) + 0.05) / (math.min(x, y) + 0.05);
}

/// Composite [fg] over [bg] when the foreground is not fully opaque. A colour
/// at 60% alpha is not the colour a reader sees, and checking it as if it were
/// reports a contrast nobody experiences.
Color _flatten(Color fg, Color bg) {
  if (fg.a >= 1.0) return fg;
  final double a = fg.a;
  return Color.from(
    alpha: 1.0,
    red: fg.r * a + bg.r * (1 - a),
    green: fg.g * a + bg.g * (1 - a),
    blue: fg.b * a + bg.b * (1 - a),
  );
}

/// WCAG "large text": >= 24px, or >= 18.66px when bold. Large text is allowed
/// 3:1 instead of 4.5:1.
bool _isLarge(TextStyle s) {
  final double size = s.fontSize ?? 14;
  final bool bold =
      (s.fontWeight?.value ?? FontWeight.w400.value) >= FontWeight.w700.value;
  return size >= 24 || (bold && size >= 18.66);
}

/// The nearest ancestor colour actually painted behind [element].
Color? _backgroundBehind(Element element, Color fallback) {
  Color? found;
  element.visitAncestorElements((Element a) {
    final Widget w = a.widget;
    Color? c;
    if (w is ColoredBox) {
      c = w.color;
    } else if (w is Container) {
      final Decoration? d = w.decoration;
      c = d is BoxDecoration ? d.color : w.color;
    } else if (w is DecoratedBox) {
      final Decoration d = w.decoration;
      c = d is BoxDecoration ? d.color : null;
    } else if (w is Material) {
      c = w.color;
    } else if (w is Scaffold) {
      c = w.backgroundColor;
    }
    if (c != null && c.a > 0) {
      found = c.a >= 1.0 ? c : _flatten(c, fallback);
      return false;
    }
    return true;
  });
  return found;
}

/* ------------------------------------------------------------------ checks */

/// SC 1.4.3 — every string a reader sees clears its threshold against the
/// surface actually painted behind it.
///
/// This is the check that would have caught the dark dialog title at 1.30:1
/// before it shipped: a token contract can be entirely green while a COMPOSED
/// screen paints a light-mode constant on a dark surface.
void g7Contrast(
  WidgetTester tester,
  G7Report report, {
  required String label,
  required Color canvas,
}) {
  for (final Element e in find.byType(Text).evaluate()) {
    final RenderObject? ro = e.renderObject;
    if (ro is! RenderParagraph) continue;
    final String text = ro.text.toPlainText().trim();
    if (text.isEmpty) continue;
    final TextStyle style = ro.text.style ?? const TextStyle();
    final Color? raw = style.color;
    if (raw == null) continue;

    final Color bg = _backgroundBehind(e, canvas) ?? canvas;
    final Color fg = _flatten(raw, bg);
    final double need = _isLarge(style) ? 3.0 : 4.5;
    final double got = contrastRatio(fg, bg);
    report.check(
      got >= need,
      '$label: "${text.length > 40 ? '${text.substring(0, 40)}…' : text}" '
      '${_hex(fg)} on ${_hex(bg)} = ${got.toStringAsFixed(2)}:1, needs $need:1',
    );
  }
}

String _hex(Color c) =>
    '#${((c.r * 255).round() << 16 | (c.g * 255).round() << 8 | (c.b * 255).round()).toRadixString(16).toUpperCase().padLeft(6, '0')}';

/// Every colour the screen paints must be a contract token.
///
/// A screen can pass contrast while still hardcoding a hex that happens to be
/// legible — and then it does not follow the palette when the palette moves.
/// The embed page this harness was built for previously held five such hexes.
void g7ContractColoursOnly(
  WidgetTester tester,
  G7Report report, {
  required String label,
  required AnvColors colors,
}) {
  final Set<int> allowed = <int>{
    for (final Color c in <Color>[
      colors.bgCanvas,
      colors.bgSurface,
      colors.bgSurfaceRaised,
      colors.bgSunken,
      colors.bgHover,
      colors.bgSelected,
      colors.bgDisabled,
      colors.bgInverse,
      colors.bgBrand,
      colors.textPrimary,
      colors.textSecondary,
      colors.textTertiary,
      colors.textDisabled,
      colors.textInverse,
      colors.textOnAccent,
      colors.textLink,
      colors.borderSubtle,
      colors.borderDefault,
      colors.borderStrong,
      colors.borderControl,
      colors.borderFocus,
      colors.borderFocusOffset,
      colors.actionPrimaryBg,
      colors.actionPrimaryBgHover,
      colors.actionPrimaryFg,
      colors.actionPrimaryBorder,
      colors.actionSecondaryBg,
      colors.actionSecondaryFg,
      colors.actionDangerBg,
      colors.actionDangerFg,
      colors.actionDangerBorder,
      colors.navRestFg,
      colors.navActiveFg,
      colors.navActiveBg,
      colors.navZoneFg,
      colors.statusSuccessFg,
      colors.statusSuccessBg,
      colors.statusSuccessBorder,
      colors.statusWarningFg,
      colors.statusWarningBg,
      colors.statusWarningBorder,
      colors.statusDangerFg,
      colors.statusDangerBg,
      colors.statusDangerBorder,
      colors.statusInfoFg,
      colors.statusInfoBg,
      colors.statusInfoBorder,
    ])
      c.toARGB32(),
  };

  void inspect(Color? c, String what) {
    if (c == null || c.a == 0) return;
    report.check(
      allowed.contains(c.toARGB32()),
      '$label: $what paints ${_hex(c)}, which is not a contract token',
    );
  }

  for (final Element e in find.byType(Text).evaluate()) {
    final RenderObject? ro = e.renderObject;
    if (ro is RenderParagraph && ro.text.toPlainText().trim().isNotEmpty) {
      inspect(ro.text.style?.color, 'text');
    }
  }
  for (final Element e in find.byType(Container).evaluate()) {
    final Container w = e.widget as Container;
    final Decoration? d = w.decoration;
    if (d is BoxDecoration) {
      inspect(d.color, 'container fill');
      // Only sides that are actually PAINTED. `Border(bottom: ...)` leaves the
      // other three as `BorderSide.none`, whose colour is an unpainted black —
      // reading it reported five phantom violations on the first run.
      final Border? b = d.border is Border ? d.border as Border : null;
      if (b != null) {
        for (final (String side, BorderSide bs) in <(String, BorderSide)>[
          ('top', b.top),
          ('bottom', b.bottom),
          ('left', b.left),
          ('right', b.right),
        ]) {
          if (bs.style == BorderStyle.none || bs.width == 0) continue;
          inspect(bs.color, '$side border');
        }
      }
    } else {
      inspect(w.color, 'container fill');
    }
  }
}

/// SC 1.4.10 (reflow) and SC 1.4.4 (200% text), by the repo's own idiom: a
/// RenderFlex overflow surfaces as a thrown exception in a widget test.
Future<void> g7Reflow(
  WidgetTester tester,
  G7Report report, {
  required String label,
  required Future<void> Function(double width, double textScale) pump,
}) async {
  for (final double w in G7.widths) {
    for (final double scale in G7.textScales) {
      await pump(w, scale);
      final Object? boom = tester.takeException();
      report.check(
        boom == null,
        '$label: overflow at ${w.toInt()}px, textScale $scale — $boom',
      );
    }
  }
}
