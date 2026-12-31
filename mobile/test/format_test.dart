import 'package:flutter_test/flutter_test.dart';
import 'package:vehicle_tracker_mobile/api_client.dart';
import 'package:vehicle_tracker_mobile/format.dart';

void main() {
  test('friendly labels', () {
    expect(friendlyClass('car'), 'Car');
    expect(friendlyClass('motorcycle'), 'Motorcycle');
    expect(friendlyClass(null), 'Vehicle');
    expect(friendlyDirection('forward'), 'IN');
    expect(friendlyDirection('reverse'), 'OUT');
  });

  test('friendlyTime relative and day labels', () {
    final now = DateTime(2026, 12, 31, 15, 0);
    expect(friendlyTime(now.subtract(const Duration(seconds: 20)).toUtc().toIso8601String(), now: now), 'Just now');
    expect(friendlyTime(now.subtract(const Duration(minutes: 5)).toUtc().toIso8601String(), now: now), '5 min ago');
    final earlierToday = DateTime(2026, 12, 31, 9, 5);
    expect(friendlyTime(earlierToday.toUtc().toIso8601String(), now: now), 'Today 9:05 AM');
    final yesterday = DateTime(2026, 12, 30, 18, 30);
    expect(friendlyTime(yesterday.toUtc().toIso8601String(), now: now), 'Yesterday 6:30 PM');
    final old = DateTime(2026, 1, 2, 7, 0);
    expect(friendlyTime(old.toUtc().toIso8601String(), now: now), 'Jan 2, 7:00 AM');
  });

  test('Manila day keys use fixed +08 offset', () {
    final lateUtc = DateTime.utc(2026, 12, 31, 17, 0);
    expect(manilaDateKey(now: lateUtc), '2027-01-01');
    expect(manilaTodayStartIso(now: lateUtc), '2027-01-01T00:00:00+08:00');
    expect(isManilaToday('2027-01-01T00:00:00+08:00', now: lateUtc), isTrue);
    expect(isManilaToday('2026-12-31T00:00:00+08:00', now: lateUtc), isFalse);
  });

  test('sums buckets by direction and class', () {
    final buckets = [
      {
        'direction': 'forward',
        'counts': {'car': 2, 'motorcycle': 1},
      },
      {
        'direction': 'reverse',
        'counts': {'car': 3},
      },
    ];
    expect(countDirections(buckets), {'in': 3, 'out': 3});
    expect(totalsByClass(buckets), {'car': 5, 'motorcycle': 1});
  });

  test('errors become plain messages', () {
    expect(friendlyError(ApiException(401, 'no')), 'Wrong password. Please check Settings.');
    expect(
      friendlyError(ApiException(400, '{"error":"rtsp source url must start with rtsp://"}')),
      'rtsp source url must start with rtsp://',
    );
    expect(
      friendlyError(ApiException(400, 'bad request')),
      'The server did not accept those details. Please check them.',
    );
    expect(friendlyError(Exception('SocketException: failed')), contains('Wi-Fi'));
  });
}
