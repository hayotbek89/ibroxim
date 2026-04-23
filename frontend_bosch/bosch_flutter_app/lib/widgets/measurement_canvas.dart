import 'package:flutter/material.dart';

/// 2D preview canvas — port of the <canvas> block in index.html
/// (drawLine: horizontal line whose length scales with mm, plus mm label).
class MeasurementCanvas extends StatelessWidget {
  final int? mm;
  const MeasurementCanvas({super.key, this.mm});

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 240,
      width: double.infinity,
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: const Color(0xFFE3E6EE)),
      ),
      clipBehavior: Clip.antiAlias,
      child: CustomPaint(
        painter: _LinePainter(mm ?? 0),
        size: Size.infinite,
      ),
    );
  }
}

class _LinePainter extends CustomPainter {
  final int mm;
  _LinePainter(this.mm);

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;

    final line = Paint()
      ..color = const Color(0xFF1976D2)
      ..strokeWidth = 4
      ..strokeCap = StrokeCap.round;

    final start = Offset(20, h / 2);
    final maxLen = (w - 40).clamp(20.0, double.infinity);
    final len = ((mm / 5000.0) * (w - 40)).clamp(20.0, maxLen);
    final end = Offset(20 + len, h / 2);
    canvas.drawLine(start, end, line);

    final textPainter = TextPainter(
      text: TextSpan(
        text: '$mm mm',
        style: const TextStyle(
          color: Color(0xFF1A1F36),
          fontWeight: FontWeight.w600,
          fontSize: 16,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    textPainter.paint(canvas, Offset(20, (h / 2) - 12 - textPainter.height));
  }

  @override
  bool shouldRepaint(covariant _LinePainter oldDelegate) => oldDelegate.mm != mm;
}
