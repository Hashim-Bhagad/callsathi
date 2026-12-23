/// A horizontal meter of square-cornered cells, in the LED style of the pixel
/// voice bars (BRAND "Motion"). The last lit cell fills part way, so the bar
/// stays exact while it reads as steps. Plain painting, no package.
library;

import 'package:material_ui/material_ui.dart';

import '../theme/tokens.dart';

class SegmentBar extends StatelessWidget {
  const SegmentBar({
    super.key,
    required this.fraction,
    required this.color,
    this.height = 8,
    this.segments = 25,
    this.gap = 2,
  });

  /// 0 to 1.
  final double fraction;
  final Color color;
  final double height;
  final int segments;
  final double gap;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: height,
    width: double.infinity,
    child: CustomPaint(
      painter: SegmentBarPainter(fraction: fraction.clamp(0, 1), color: color, segments: segments, gap: gap),
    ),
  );
}

class SegmentBarPainter extends CustomPainter {
  SegmentBarPainter({required this.fraction, required this.color, required this.segments, required this.gap});
  final double fraction;
  final Color color;
  final int segments;
  final double gap;

  @override
  void paint(Canvas canvas, Size size) {
    final cell = (size.width - gap * (segments - 1)) / segments;
    if (cell <= 0) return;
    final track = Paint()..color = Palette.ink3;
    final lit = Paint()..color = color;
    const r = Radius.circular(1.5);
    for (var i = 0; i < segments; i++) {
      final x = i * (cell + gap);
      final rect = Rect.fromLTWH(x, 0, cell, size.height);
      canvas.drawRRect(RRect.fromRectAndRadius(rect, r), track);
      final fill = (fraction * segments - i).clamp(0.0, 1.0);
      if (fill > 0) {
        canvas.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(x, 0, cell * fill, size.height), r), lit);
      }
    }
  }

  @override
  bool shouldRepaint(SegmentBarPainter old) =>
      old.fraction != fraction || old.color != color || old.segments != segments || old.gap != gap;
}
