import 'dart:math' as math;

import 'package:flutter/material.dart';

/// Colours of the "Ping P" logo.
abstract final class LogoColors {
  static const green = Color(0xFF0C5045);
  static const lime = Color(0xFFC9F560);
  static const accent = Color(0xFF0C7A5F);
  static const ink = Color(0xFF0B2E2A);
}

/// The PingMe mark: a P with a ping dot at its centre.
class PingMark extends StatelessWidget {
  const PingMark({super.key, this.height = 48, this.color = LogoColors.green, this.dotColor});

  final double height;
  final Color color;

  /// Defaults to [color].
  final Color? dotColor;

  @override
  Widget build(BuildContext context) => CustomPaint(
        size: Size(height * _MarkPainter.width / _MarkPainter.height, height),
        painter: _MarkPainter(color, dotColor ?? color),
      );
}

/// The app-icon tile: lime mark on dark green, as on the home screen.
class PingMeLogo extends StatelessWidget {
  const PingMeLogo({super.key, this.size = 88});

  final double size;

  @override
  Widget build(BuildContext context) => Semantics(
        label: 'PingMe',
        image: true,
        child: Container(
          width: size,
          height: size,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: LogoColors.green,
            borderRadius: BorderRadius.circular(size * 0.22),
            boxShadow: [
              BoxShadow(
                color: LogoColors.green.withValues(alpha: 0.30),
                blurRadius: size * 0.36,
                offset: Offset(0, size * 0.14),
              ),
            ],
          ),
          child: PingMark(height: size * 0.66, color: LogoColors.lime),
        ),
      );
}

/// "PingMe" with "Me" in the accent green, as in the logo.
class PingMeWordmark extends StatelessWidget {
  const PingMeWordmark({super.key, this.style});

  final TextStyle? style;

  @override
  Widget build(BuildContext context) {
    final base = style ?? Theme.of(context).textTheme.headlineLarge;
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Text.rich(
      TextSpan(children: [
        TextSpan(text: 'Ping', style: TextStyle(color: dark ? Colors.white : LogoColors.ink)),
        TextSpan(text: 'Me', style: TextStyle(color: dark ? LogoColors.lime : LogoColors.accent)),
      ]),
      style: base?.copyWith(fontWeight: FontWeight.w800),
      textAlign: TextAlign.center,
    );
  }
}

/// Draws the mark in its own 234 x 309 box (same geometry as the Android icon).
class _MarkPainter extends CustomPainter {
  _MarkPainter(this.color, this.dotColor);

  static const width = 234.0;
  static const height = 309.0;

  final Color color;
  final Color dotColor;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.scale(size.width / width, size.height / height);
    final stroke = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 44
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    // Stem up, round the bowl clockwise (270 degrees), then the short tail back left.
    final path = Path()
      ..moveTo(22, 287)
      ..lineTo(22, 117)
      ..arcTo(Rect.fromCircle(center: const Offset(117, 117), radius: 95), math.pi, 1.5 * math.pi, false)
      ..lineTo(84, 212);
    canvas.drawPath(path, stroke);
    canvas.drawCircle(const Offset(117, 117), 31, Paint()..color = dotColor);
  }

  @override
  bool shouldRepaint(_MarkPainter old) => old.color != color || old.dotColor != dotColor;
}
