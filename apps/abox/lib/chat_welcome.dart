part of 'chat.dart';

class _Welcome extends StatelessWidget {
  const _Welcome();
  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme;
    final phone = phoneLayout(context);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(
          width: phone ? 284 : 312,
          height: phone ? 118 : 130,
          child: CustomPaint(
            painter: _ConnectionSketch(
              c.primary,
              c.surface,
              c.brightness == Brightness.dark,
            ),
            child: Center(
              child: Image.asset('assets/logo.png', width: phone ? 50 : 58),
            ),
          ),
        ),
        const SizedBox(height: 6),
        Text(
          '今天想做点什么？',
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: phone ? 24 : 28,
            height: 1.35,
            fontWeight: FontWeight.w600,
            letterSpacing: -.5,
          ),
        ),
        const SizedBox(height: 26),
      ],
    );
  }
}

class _ConnectionSketch extends CustomPainter {
  const _ConnectionSketch(this.accent, this.surface, this.dark);
  final Color accent, surface;
  final bool dark;
  @override
  void paint(Canvas canvas, Size size) {
    canvas.scale(size.width / 300, size.height / 122);
    final line = Paint()
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeWidth = 1.5
      ..color = Color.lerp(accent, surface, dark ? 0.28 : .32)!;
    final fill = Paint()..color = Color.lerp(surface, accent, .11)!;
    canvas.save();
    canvas.translate(150, 68);
    canvas.scale(1, .36);
    canvas.drawCircle(
      Offset.zero,
      146,
      Paint()
        ..shader = RadialGradient(
          colors: [
            const Color(0xff38c9ae).withValues(alpha: dark ? 0.32 : .43),
            const Color(0x0038c9ae),
          ],
        ).createShader(Rect.fromCircle(center: Offset.zero, radius: 146)),
    );
    canvas.restore();
    final arc = Path()
      ..moveTo(57, 66)
      ..quadraticBezierTo(75, 15, 137, 50)
      ..moveTo(165, 52)
      ..quadraticBezierTo(224, 8, 246, 65);
    for (final m in arc.computeMetrics()) {
      for (double d = 0; d < m.length; d += 7) {
        canvas.drawPath(m.extractPath(d, d + 2), line);
      }
    }
    void rect(double x, double y, double w, double h, double r) {
      final shape = RRect.fromRectAndRadius(
        Rect.fromLTWH(x, y, w, h),
        Radius.circular(r),
      );
      canvas.drawRRect(shape, fill);
      canvas.drawRRect(shape, line);
    }

    void stroke(double x, double y, double dx, double dy) =>
        canvas.drawLine(Offset(x, y), Offset(x + dx, y + dy), line);
    canvas.save();
    canvas.translate(56, 78);
    canvas.rotate(-.17);
    rect(-14, -24, 28, 48, 5);
    stroke(-4, -20, 8, 0);
    stroke(-3, 20, 6, 0);
    canvas.drawPath(
      Path()
        ..moveTo(-11, 11)
        ..lineTo(-4, -4)
        ..lineTo(1, 3)
        ..lineTo(5, -1)
        ..lineTo(11, 11)
        ..close(),
      Paint()..color = line.color.withValues(alpha: .45),
    );
    canvas.drawCircle(const Offset(5, -9), 2.7, Paint()..color = line.color);
    canvas.restore();
    canvas.save();
    canvas.translate(239, 77);
    canvas.rotate(.14);
    rect(-24, -20, 48, 32, 3);
    rect(-29, 13, 58, 5, 2);
    stroke(-4, 15, 8, 0);
    canvas.drawPath(
      Path()
        ..moveTo(-8, -10)
        ..relativeLineTo(6, 0)
        ..relativeLineTo(3, 3)
        ..relativeLineTo(7, 0)
        ..relativeLineTo(0, 9)
        ..relativeLineTo(-16, 0)
        ..close(),
      Paint()..color = line.color.withValues(alpha: .55),
    );
    canvas.restore();
    for (final (x, y, r) in [
      (97.0, 25.0, 5.0),
      (198.0, 55.0, 5.0),
      (185.0, 17.0, 2.0),
      (265.0, 35.0, 2.0),
      (94.0, 67.0, 2.0),
    ]) {
      canvas.drawPath(
        Path()
          ..moveTo(x, y - r)
          ..quadraticBezierTo(x, y, x + r, y)
          ..quadraticBezierTo(x, y, x, y + r)
          ..quadraticBezierTo(x, y, x - r, y)
          ..quadraticBezierTo(x, y, x, y - r),
        line,
      );
    }
    line.strokeWidth = .7;
    stroke(25, 106, 50, 0);
    stroke(85, 106, 8, 0);
    stroke(206, 106, 42, 0);
    stroke(259, 106, 14, 0);
  }

  @override
  bool shouldRepaint(_ConnectionSketch old) =>
      old.accent != accent || old.surface != surface || old.dark != dark;
}
