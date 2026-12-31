double clamp01(double v) => v < 0 ? 0 : (v > 1 ? 1 : v);

double clampRange(double v, double lo, double hi) => v < lo ? lo : (v > hi ? hi : v);

/// Moves a whole normalized line by (dx, dy), keeping both ends in 0..1.
({double x1, double y1, double x2, double y2}) moveLine({
  required double x1,
  required double y1,
  required double x2,
  required double y2,
  required double dx,
  required double dy,
}) {
  final minX = x1 < x2 ? x1 : x2;
  final maxX = x1 > x2 ? x1 : x2;
  final minY = y1 < y2 ? y1 : y2;
  final maxY = y1 > y2 ? y1 : y2;
  final cdx = dx.clamp(-minX, 1.0 - maxX).toDouble();
  final cdy = dy.clamp(-minY, 1.0 - maxY).toDouble();
  return (x1: x1 + cdx, y1: y1 + cdy, x2: x2 + cdx, y2: y2 + cdy);
}
