import 'package:flutter_test/flutter_test.dart';
import 'package:vehicle_tracker_mobile/line_math.dart';

void main() {
  test('clamp01 keeps coordinates inside the frame', () {
    expect(clamp01(-0.4), 0);
    expect(clamp01(0.25), 0.25);
    expect(clamp01(1.8), 1);
    expect(clampRange(0.9, 0.1, 0.5), 0.5);
    expect(clampRange(0.2, 0.1, 0.5), 0.2);
  });

  test('moveLine shifts both ends and stops at the edges', () {
    final moved = moveLine(x1: 0.2, y1: 0.4, x2: 0.8, y2: 0.4, dx: 0.5, dy: -0.6);
    expect(moved.x1, closeTo(0.4, 1e-9));
    expect(moved.x2, closeTo(1.0, 1e-9));
    expect(moved.y1, closeTo(0.0, 1e-9));
    expect(moved.y2, closeTo(0.0, 1e-9));
  });
}
