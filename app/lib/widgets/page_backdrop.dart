import 'package:flutter/material.dart';

import '../core/hrms_clay.dart';
import '../core/theme.dart';

/// The STANDARD app page background — a soft [AppGradients.pageWash] gradient (light mode) with a
/// faint 48px grid + three corner accent ribbons painted over it. This is the exact backdrop the
/// [AppShell] renders behind every page; extracted here so standalone full-screen pages (import
/// wizard, onboarding) can match it WITHOUT the shell. [child], if given, renders above the backdrop
/// and is sized to fill (mirrors the old AppShell `Stack(Positioned.fill)` behaviour, so a short page
/// still gets a full-bleed backdrop).
class PageBackdrop extends StatelessWidget {
  const PageBackdrop({super.key, this.child});

  final Widget? child;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final clay = context.hrmsClay;
    final clayEnabled = context.isHrmsClay;
    final backdrop = DecoratedBox(
      decoration: BoxDecoration(
        gradient: clayEnabled
            ? clay.bodyGradient
            : (colors.isDark ? null : AppGradients.pageWash),
        color: clayEnabled ? null : (colors.isDark ? colors.canvas : null),
      ),
      child: CustomPaint(
        painter: clayEnabled
            ? HrmsClayBackdropPainter(tokens: clay)
            : BackdropPainter(dark: colors.isDark),
        size: Size.infinite,
      ),
    );
    if (child == null) return backdrop;
    return Stack(fit: StackFit.expand, children: [backdrop, child!]);
  }
}

/// Opaque corner reliefs over the HRMS clay canvas. The paired directional
/// shadows create a sculpted body without a glass layer or backdrop blur.
class HrmsClayBackdropPainter extends CustomPainter {
  const HrmsClayBackdropPainter({required this.tokens});

  final HrmsClayTokens tokens;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;

    void sculpt(Path path, Color fill) {
      canvas.save();
      canvas.translate(-AppSpacing.xs, -AppSpacing.xs);
      canvas.drawShadow(path, tokens.highlightShadow, AppSpacing.lg, false);
      canvas.restore();
      canvas.drawShadow(path, tokens.depthShadow, AppSpacing.xl, false);
      canvas.drawPath(path, Paint()..color = fill);
    }

    final upper = Path()
      ..moveTo(size.width * 0.62, 0)
      ..lineTo(size.width, 0)
      ..lineTo(size.width, size.height * 0.24)
      ..cubicTo(
        size.width * 0.88,
        size.height * 0.20,
        size.width * 0.72,
        size.height * 0.13,
        size.width * 0.62,
        0,
      )
      ..close();
    sculpt(upper, tokens.lilac);

    final lower = Path()
      ..moveTo(0, size.height * 0.76)
      ..cubicTo(
        size.width * 0.12,
        size.height * 0.82,
        size.width * 0.28,
        size.height * 0.91,
        size.width * 0.40,
        size.height,
      )
      ..lineTo(0, size.height)
      ..close();
    sculpt(lower, tokens.mint);

    final lowerRight = Path()
      ..moveTo(size.width * 0.82, size.height)
      ..quadraticBezierTo(
        size.width * 0.94,
        size.height * 0.83,
        size.width,
        size.height * 0.76,
      )
      ..lineTo(size.width, size.height)
      ..close();
    sculpt(lowerRight, tokens.peach);
  }

  @override
  bool shouldRepaint(covariant HrmsClayBackdropPainter oldDelegate) =>
      oldDelegate.tokens.isDark != tokens.isDark;
}

/// Paints the faint 48px grid + three corner accent ribbons over the [PageBackdrop] gradient.
class BackdropPainter extends CustomPainter {
  const BackdropPainter({this.dark = false});

  final bool dark;

  @override
  void paint(Canvas canvas, Size size) {
    final grid = Paint()
      ..color = dark
          ? Colors.white.withValues(alpha: 0.022)
          : AppColors.primary.withValues(alpha: 0.035)
      ..strokeWidth = 1;
    const step = 48.0;
    for (double x = 0; x <= size.width; x += step) {
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), grid);
    }
    for (double y = 0; y <= size.height; y += step) {
      canvas.drawLine(Offset(0, y), Offset(size.width, y), grid);
    }

    void ribbon(List<Offset> points, Color color) {
      final paint = Paint()..color = color;
      final path = Path()..moveTo(points.first.dx, points.first.dy);
      for (final p in points.skip(1)) {
        path.lineTo(p.dx, p.dy);
      }
      path.close();
      canvas.drawPath(path, paint);
    }

    ribbon([
      Offset(size.width * .58, 0),
      Offset(size.width, 0),
      Offset(size.width, size.height * .18),
      Offset(size.width * .64, size.height * .08),
    ], AppColors.accentBlue.withValues(alpha: 0.055));
    ribbon([
      Offset(0, size.height * .82),
      Offset(size.width * .38, size.height),
      Offset(0, size.height),
    ], AppColors.secondary.withValues(alpha: 0.06));
    ribbon([
      Offset(size.width * .76, size.height),
      Offset(size.width, size.height * .72),
      Offset(size.width, size.height),
    ], AppColors.tertiary.withValues(alpha: 0.045));
  }

  @override
  bool shouldRepaint(covariant BackdropPainter oldDelegate) =>
      oldDelegate.dark != dark;
}
