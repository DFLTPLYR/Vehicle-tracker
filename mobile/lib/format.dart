import 'dart:convert';

import 'api_client.dart';

String friendlyClass(String? raw) {
  switch ((raw ?? '').toLowerCase()) {
    case 'car':
      return 'Car';
    case 'motorcycle':
      return 'Motorcycle';
    case 'bus':
      return 'Bus';
    case 'truck':
      return 'Truck';
    case '':
      return 'Vehicle';
    default:
      final s = raw!;
      return s[0].toUpperCase() + s.substring(1);
  }
}

// Forward = entering (IN), reverse = leaving (OUT). Swap here if a camera's
// counting line is oriented the other way.
String friendlyDirection(String? raw) {
  switch ((raw ?? '').toLowerCase()) {
    case 'forward':
      return 'IN';
    case 'reverse':
      return 'OUT';
    default:
      return (raw ?? '').toUpperCase();
  }
}

String friendlyClock(DateTime t) {
  final local = t.toLocal();
  final hour = local.hour % 12 == 0 ? 12 : local.hour % 12;
  final minute = local.minute.toString().padLeft(2, '0');
  return '$hour:$minute ${local.hour >= 12 ? 'PM' : 'AM'}';
}

const _months = [
  'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
  'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
];

String friendlyTime(String? iso, {DateTime? now}) {
  if (iso == null || iso.isEmpty) return '';
  final t = DateTime.tryParse(iso)?.toLocal();
  if (t == null) return iso;
  final n = (now ?? DateTime.now()).toLocal();
  final diff = n.difference(t);
  if (!diff.isNegative && diff.inSeconds < 60) return 'Just now';
  if (!diff.isNegative && diff.inMinutes < 60) return '${diff.inMinutes} min ago';
  final today = DateTime(n.year, n.month, n.day);
  final day = DateTime(t.year, t.month, t.day);
  final dayDiff = today.difference(day).inDays;
  final hm = friendlyClock(t);
  if (dayDiff == 0) return 'Today $hm';
  if (dayDiff == 1) return 'Yesterday $hm';
  final md = '${_months[t.month - 1]} ${t.day}';
  return t.year == n.year ? '$md, $hm' : '${_months[t.month - 1]} ${t.day}, ${t.year} $hm';
}

/// Date key (`YYYY-MM-DD`) for the backend's fixed Asia/Manila (+08) buckets.
String manilaDateKey({DateTime? now}) {
  final mla = (now ?? DateTime.now()).toUtc().add(const Duration(hours: 8));
  final y = mla.year.toString().padLeft(4, '0');
  final m = mla.month.toString().padLeft(2, '0');
  final d = mla.day.toString().padLeft(2, '0');
  return '$y-$m-$d';
}

String manilaTodayStartIso({DateTime? now}) =>
    '${manilaDateKey(now: now)}T00:00:00+08:00';

bool isManilaToday(String? periodStart, {DateTime? now}) =>
    (periodStart ?? '').startsWith(manilaDateKey(now: now));

/// Sums count buckets into `in`/`out` totals.
Map<String, int> countDirections(Iterable<dynamic> buckets) {
  final totals = <String, int>{'in': 0, 'out': 0};
  for (final b in buckets) {
    final m = (b as Map).cast<String, dynamic>();
    final key = (m['direction'] ?? '').toString().toLowerCase() == 'reverse'
        ? 'out'
        : 'in';
    final counts = (m['counts'] as Map?)?.cast<String, dynamic>() ?? const {};
    for (final v in counts.values) {
      totals[key] = totals[key]! + ((v as num?)?.toInt() ?? 0);
    }
  }
  return totals;
}

Map<String, int> totalsByClass(Iterable<dynamic> buckets) {
  final out = <String, int>{};
  for (final b in buckets) {
    final counts =
        ((b as Map)['counts'] as Map?)?.cast<String, dynamic>() ?? const {};
    counts.forEach((k, v) {
      out[k] = (out[k] ?? 0) + ((v as num?)?.toInt() ?? 0);
    });
  }
  return out;
}

String friendlyError(Object error) {
  if (error is ApiException) {
    if (error.statusCode == 401 || error.statusCode == 403) {
      return 'Wrong password. Please check Settings.';
    }
    if (error.statusCode == 404) return 'Not found on the server.';
    if (error.statusCode == 400 || error.statusCode == 409) {
      try {
        final decoded = jsonDecode(error.body);
        if (decoded is Map && decoded['error'] is String) {
          return decoded['error'] as String;
        }
      } catch (_) {
        // Fall through to the generic message below.
      }
      return 'The server did not accept those details. Please check them.';
    }
    return 'The server had a problem (${error.statusCode}). Please try again.';
  }
  final s = error.toString().toLowerCase();
  if (s.contains('timeout') ||
      s.contains('socket') ||
      s.contains('clientexception') ||
      s.contains('failed host lookup') ||
      s.contains('connection') ||
      s.contains('network')) {
    return 'Cannot reach the server. Check the phone Wi-Fi and try again.';
  }
  return 'Something went wrong. Please try again.';
}
