import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:vehicle_tracker_mobile/mjpeg_view.dart';

void main() {
  test('parses a complete MJPEG frame', () {
    final jpeg = [0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3, 0xFF, 0xD9];
    final header = '--frame\r\nContent-Type: image/jpeg\r\n'
        'Content-Length: ${jpeg.length}\r\n\r\n';
    final buffer = [...latin1.encode(header), ...jpeg, 13, 10];
    final parsed = tryParseMjpegFrame(buffer);
    expect(parsed, isNotNull);
    expect(parsed!.jpeg, equals(jpeg));
    expect(parsed.consumed, equals(buffer.length));
  });

  test('returns null for incomplete frames', () {
    final header = '--frame\r\nContent-Type: image/jpeg\r\n'
        'Content-Length: 10\r\n\r\n';
    expect(tryParseMjpegFrame(latin1.encode(header)), isNull);
    expect(tryParseMjpegFrame(latin1.encode(header) + [1, 2, 3]), isNull);
    expect(tryParseMjpegFrame([]), isNull);
  });
}
