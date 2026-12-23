/// A speech bubble in the pixel language: square steps for corners, and a
/// stepped tail that points up at who said it. Still, so it costs nothing.
library;

import 'package:material_ui/material_ui.dart';

class PixelBubbleBorder extends ShapeBorder {
  const PixelBubbleBorder();

  /// One pixel of the shape.
  static const cell = 4.0;

  /// The tail is three pixels high, inside the shape's own box.
  static const tail = cell * 3;

  @override
  EdgeInsetsGeometry get dimensions => const EdgeInsets.only(top: tail);

  @override
  Path getOuterPath(Rect rect, {TextDirection? textDirection}) {
    const c = cell;
    final l = rect.left, r = rect.right, t = rect.top + tail, b = rect.bottom;
    final x = r - c * 9;
    return Path()
      ..addPolygon([
        Offset(l, t + 2 * c), Offset(l + c, t + 2 * c), Offset(l + c, t + c), Offset(l + 2 * c, t + c), Offset(l + 2 * c, t), //
        // The tail.
        Offset(x, t), Offset(x, t - c), Offset(x + c, t - c), Offset(x + c, t - 2 * c), Offset(x + 2 * c, t - 2 * c), Offset(x + 2 * c, t - 3 * c), //
        Offset(x + 3 * c, t - 3 * c), Offset(x + 3 * c, t - 2 * c), Offset(x + 4 * c, t - 2 * c), Offset(x + 4 * c, t - c), Offset(x + 5 * c, t - c), Offset(x + 5 * c, t), //
        Offset(r - 2 * c, t), Offset(r - 2 * c, t + c), Offset(r - c, t + c), Offset(r - c, t + 2 * c), Offset(r, t + 2 * c), //
        Offset(r, b - 2 * c), Offset(r - c, b - 2 * c), Offset(r - c, b - c), Offset(r - 2 * c, b - c), Offset(r - 2 * c, b), //
        Offset(l + 2 * c, b), Offset(l + 2 * c, b - c), Offset(l + c, b - c), Offset(l + c, b - 2 * c), Offset(l, b - 2 * c), //
      ], true);
  }

  @override
  Path getInnerPath(Rect rect, {TextDirection? textDirection}) => getOuterPath(rect);

  @override
  void paint(Canvas canvas, Rect rect, {TextDirection? textDirection}) {}

  @override
  ShapeBorder scale(double t) => this;
}
