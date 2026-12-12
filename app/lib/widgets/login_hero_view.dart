import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart' show Ticker;

import '../pages/landing/landing_style.dart';

/// The login / sign-up left-panel hero: a pure-Flutter **constellation** — a
/// field of slowly-drifting, brand-coloured nodes joined by faint links, with a
/// soft radial opacity falloff so the field melts into the page gradient at
/// every edge (no visible "box").
///
/// It paints straight onto the Flutter canvas, so it composites cleanly with the
/// [AuthShell] gradient + glow orbs on EVERY target — web, mobile, desktop, and
/// the VM widget tests. That is the whole point of the rewrite: the old intro was
/// a transparent Three.js scene served from `web/login_hero.html` inside an
/// `<iframe>` platform view, and Flutter-web's CanvasKit renderer can only draw a
/// platform view as a SEPARATE, visibly-rectangular DOM layer — it never blends
/// with the canvas gradient behind it, which is exactly the "box" we are killing.
/// (The old `login_hero.html` + the web/stub seam files were removed with this.)
Widget loginHeroView() => const LoginHeroView();

class LoginHeroView extends StatefulWidget {
  const LoginHeroView({super.key});

  @override
  State<LoginHeroView> createState() => _LoginHeroViewState();
}

class _LoginHeroViewState extends State<LoginHeroView>
    with SingleTickerProviderStateMixin {
  // The simulation runs in NORMALISED space (x, y ∈ [0, 1]) so it is fully
  // decoupled from the widget's pixel size — the painter scales the field to
  // whatever box it is given, and a resize never needs a re-seed.
  static const int _count = 60;

  final List<_Node> _nodes = [];
  // A plain counter is the lightest valid repaint signal for the painter: bump
  // it each tick and the CustomPaint repaints without rebuilding the tree.
  final ValueNotifier<int> _repaint = ValueNotifier<int>(0);
  late final Ticker _ticker;
  Duration _last = Duration.zero;
  bool _animate = true;

  @override
  void initState() {
    super.initState();
    // Fixed seed → a stable, repeatable layout (no flicker between hot reloads,
    // deterministic for any future golden test).
    final rng = math.Random(7);
    for (var i = 0; i < _count; i++) {
      _nodes.add(
        _Node(
          x: rng.nextDouble(),
          y: rng.nextDouble(),
          // Slow drift — a few percent of the panel per second, any direction.
          vx: (rng.nextDouble() - 0.5) * 0.05,
          vy: (rng.nextDouble() - 0.5) * 0.05,
          radius: 1.0 + rng.nextDouble() * 1.5,
          color: _palette[rng.nextInt(_palette.length)],
          phase: rng.nextDouble() * math.pi * 2,
          twSpeed: 0.6 + rng.nextDouble() * 1.4,
        ),
      );
    }
    _ticker = createTicker(_onTick)..start();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Honour the OS "reduce motion" accessibility setting: hold one static frame
    // instead of animating. (The seeded layout has already painted, so stopping
    // the ticker simply freezes a complete, non-blank frame.)
    _animate = !(MediaQuery.maybeOf(context)?.disableAnimations ?? false);
    if (_animate) {
      if (!_ticker.isActive) {
        _last = Duration.zero; // Ticker restarts its clock at 0 → keep dt sane.
        _ticker.start();
      }
    } else if (_ticker.isActive) {
      _ticker.stop();
    }
  }

  void _onTick(Duration elapsed) {
    // Real elapsed-time integration so the drift speed is frame-rate independent.
    final dt = ((elapsed - _last).inMicroseconds / 1e6).clamp(0.0, 0.05);
    _last = elapsed;
    final t = elapsed.inMicroseconds / 1e6;
    for (final n in _nodes) {
      n.x += n.vx * dt;
      n.y += n.vy * dt;
      // Reflect off the [0, 1] bounds so nodes never escape the panel.
      if (n.x <= 0 || n.x >= 1) {
        n.vx = -n.vx;
        n.x = n.x.clamp(0.0, 1.0);
      }
      if (n.y <= 0 || n.y >= 1) {
        n.vy = -n.vy;
        n.y = n.y.clamp(0.0, 1.0);
      }
      // Gentle per-node twinkle.
      n.tw = 0.7 + 0.3 * math.sin(t * n.twSpeed + n.phase);
    }
    _repaint.value++;
  }

  @override
  void dispose() {
    _ticker.dispose();
    _repaint.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Purely decorative → keep it out of the semantics tree (the old <iframe>
    // intro was likewise aria-hidden).
    return ExcludeSemantics(
      child: RepaintBoundary(
        child: CustomPaint(
          painter: _ConstellationPainter(_nodes, _repaint),
          child: const SizedBox.expand(),
        ),
      ),
    );
  }
}

/// Brand glows used for the nodes — the same palette the auth surface already
/// uses, so the field reads as part of the screen rather than a bolt-on.
const List<Color> _palette = [
  LandingStyle.glowPurple,
  LandingStyle.glowViolet,
  LandingStyle.glowTeal,
];

/// Soft indigo for the connecting links.
const Color _lineColor = LandingStyle.glowLink;

class _ConstellationPainter extends CustomPainter {
  _ConstellationPainter(this.nodes, Listenable repaint)
    : super(repaint: repaint);

  final List<_Node> nodes;

  // Soft circular mask that fades the field into the page gradient at the edges
  // — this is what removes any rectangular boundary ("box").
  static const double _maskCx = 0.46;
  static const double _maskCy = 0.48;
  static const double _maskReach = 0.62;
  // A link forms between two nodes within this fraction of the shorter side.
  static const double _linkFraction = 0.34;
  static const double _linkAlpha = 0.55;
  static const double _haloAlpha = 0.52;
  static const double _coreAlpha = 0.95;

  double _falloff(double nx, double ny) {
    final dx = (nx - _maskCx) / _maskReach;
    final dy = (ny - _maskCy) / _maskReach;
    return (1 - math.sqrt(dx * dx + dy * dy)).clamp(0.0, 1.0);
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final w = size.width, h = size.height;
    final link = (size.shortestSide * _linkFraction).clamp(90.0, 190.0);
    final linkSq = link * link;

    // Links first, so the nodes sit on top of their own connections.
    final linePaint = Paint()
      ..blendMode = BlendMode.plus
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.8;
    for (var i = 0; i < nodes.length; i++) {
      final a = nodes[i];
      final ax = a.x * w, ay = a.y * h;
      for (var j = i + 1; j < nodes.length; j++) {
        final b = nodes[j];
        final bx = b.x * w, by = b.y * h;
        final dx = ax - bx, dy = ay - by;
        final dSq = dx * dx + dy * dy;
        if (dSq >= linkSq) continue;
        final fall = _falloff((a.x + b.x) / 2, (a.y + b.y) / 2);
        if (fall <= 0.02) continue;
        final alpha = (1 - math.sqrt(dSq) / link) * _linkAlpha * fall;
        if (alpha <= 0.01) continue;
        linePaint.color = _lineColor.withValues(alpha: alpha.clamp(0.0, 1.0));
        canvas.drawLine(Offset(ax, ay), Offset(bx, by), linePaint);
      }
    }

    // Nodes: a soft additive halo under a bright core.
    final halo = Paint()
      ..blendMode = BlendMode.plus
      ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 5);
    final core = Paint()..blendMode = BlendMode.plus;
    for (final n in nodes) {
      final fall = _falloff(n.x, n.y);
      if (fall <= 0.02) continue;
      final b = fall * n.tw; // combined brightness (edge fade × twinkle)
      final c = Offset(n.x * w, n.y * h);
      halo.color = n.color.withValues(alpha: (_haloAlpha * b).clamp(0.0, 1.0));
      canvas.drawCircle(c, n.radius * 3.6, halo);
      core.color = n.color.withValues(alpha: (_coreAlpha * b).clamp(0.0, 1.0));
      canvas.drawCircle(c, n.radius * 0.9, core);
    }
  }

  // Repaint is driven by the [Listenable] passed to super, not by delegate
  // identity, so this can stay false.
  @override
  bool shouldRepaint(covariant _ConstellationPainter oldDelegate) => false;
}

class _Node {
  _Node({
    required this.x,
    required this.y,
    required this.vx,
    required this.vy,
    required this.radius,
    required this.color,
    required this.phase,
    required this.twSpeed,
  });

  double x, y, vx, vy;
  final double radius;
  final Color color;
  final double phase, twSpeed;
  double tw = 1.0;
}
