import 'dart:async';

import 'package:flutter/material.dart';

import '../api_client.dart';
import '../format.dart';
import 'add_camera_screen.dart';
import 'camera_detail_screen.dart';

/// Home screen: today's cars IN/OUT at a glance, per-camera totals, and a
/// simple history timeline built from /api/v1/cameras/{id}/counts.
class DashboardScreen extends StatefulWidget {
  final ApiClient client;
  const DashboardScreen({super.key, required this.client});

  @override
  State<DashboardScreen> createState() => _DashboardScreenState();
}

class _DashboardScreenState extends State<DashboardScreen> {
  String _period = 'day';
  _HomeData? _data;
  Object? _error;
  bool _loading = true;
  bool _stale = false;
  DateTime? _updated;
  int _requestId = 0;
  bool _busy = false;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _load();
    _timer = Timer.periodic(const Duration(seconds: 5), (_) => _load());
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<_HomeData> _fetch(String period) async {
    final cams = (await widget.client.cameras()).cast<Map<String, dynamic>>();
    final today = <String, List<Map<String, dynamic>>>{};
    final counts = <String, List<Map<String, dynamic>>>{};
    for (final c in cams) {
      final id = c['id'].toString();
      final dayBuckets = _buckets(await widget.client.counts(id, 'day'));
      today[id] = dayBuckets
          .where((b) => isManilaToday(b['period_start']?.toString()))
          .toList();
      counts[id] = period == 'day'
          ? dayBuckets
          : _buckets(await widget.client.counts(id, period));
    }
    return _HomeData(cameras: cams, today: today, counts: counts, period: period);
  }

  Future<void> _load({bool force = false}) async {
    if (_busy && !force) return;
    _busy = true;
    final id = ++_requestId;
    final period = _period;
    try {
      final data = await _fetch(period);
      if (!mounted || id != _requestId) return;
      setState(() {
        _data = data;
        _error = null;
        _loading = false;
        _stale = false;
        _updated = DateTime.now();
      });
    } catch (e) {
      if (!mounted || id != _requestId) return;
      // Keep showing the last good data, but tell the user it may be old.
      if (_data == null) {
        setState(() {
          _error = e;
          _loading = false;
        });
      } else {
        setState(() => _stale = true);
      }
    } finally {
      if (id == _requestId) _busy = false;
    }
  }

  void _retry() {
    setState(() {
      _loading = true;
      _error = null;
    });
    _load(force: true);
  }

  void _selectPeriod(String period) {
    setState(() {
      _period = period;
      _data = null;
      _error = null;
      _loading = true;
      _stale = false;
    });
    _load(force: true);
  }

  Future<void> _addCamera() async {
    final added = await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (_) => AddCameraScreen(client: widget.client),
      ),
    );
    if (added == true) _load(force: true);
  }

  @override
  Widget build(BuildContext context) {
    if (_loading && _data == null) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null && _data == null) {
      return ListView(
        padding: const EdgeInsets.all(24),
        children: [
          const SizedBox(height: 24),
          Icon(Icons.cloud_off, size: 64, color: Colors.grey.shade600),
          const SizedBox(height: 12),
          Text(
            friendlyError(_error!),
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.titleMedium,
          ),
          const SizedBox(height: 20),
          FilledButton.icon(
            onPressed: _retry,
            icon: const Icon(Icons.refresh),
            label: const Text('Try again'),
          ),
        ],
      );
    }
    final data = _data!;
    final todayBuckets = _flatten(data.today.values);
    final todayDirs = countDirections(todayBuckets);
    final todayClasses = totalsByClass(todayBuckets);
    final periodClasses = totalsByClass(_flatten(data.counts.values));
    final timeline = _timeline(data);
    final maxTimeline = timeline.fold<int>(0, (a, e) => e.value > a ? e.value : a);

    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(16),
        children: [
          if (_stale)
            Card(
              margin: const EdgeInsets.only(bottom: 12),
              color: Colors.red.shade50,
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Row(
                  children: [
                    Icon(Icons.cloud_off, color: Colors.red.shade700, size: 32),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        'Cannot reach the server. Numbers may be old.',
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w600,
                          color: Colors.red.shade900,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          Row(
            children: [
              Expanded(
                child: Text('Cars today', style: Theme.of(context).textTheme.titleLarge),
              ),
              if (_updated != null)
                Text(
                  'Updated ${friendlyClock(_updated!)}',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: _BigCount(
                  label: 'CARS IN',
                  value: todayDirs['in']!,
                  icon: Icons.login,
                  color: Colors.green.shade700,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: _BigCount(
                  label: 'CARS OUT',
                  value: todayDirs['out']!,
                  icon: Icons.logout,
                  color: Colors.orange.shade800,
                ),
              ),
            ],
          ),
          const SizedBox(height: 20),
          Text('By vehicle type (today)', style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 8),
          _ClassBars(totals: todayClasses, emptyText: 'No cars counted yet today.'),
          const SizedBox(height: 20),
          Text('Cameras', style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 8),
          if (data.cameras.isEmpty) ...[
            const Text('No cameras configured yet.'),
            const SizedBox(height: 8),
            FilledButton.icon(
              onPressed: _addCamera,
              icon: const Icon(Icons.add),
              label: const Text('Add camera'),
            ),
          ] else
            ...data.cameras.map((c) {
              final id = c['id'].toString();
              final dirs = countDirections(data.today[id] ?? const []);
              final running = c['running'] == true;
              final name = c['name']?.toString() ?? id;
              return Card(
                margin: const EdgeInsets.only(bottom: 10),
                child: ListTile(
                  leading: Icon(
                    running ? Icons.videocam : Icons.videocam_off,
                    size: 36,
                    color: running ? Colors.green.shade700 : Colors.grey.shade600,
                  ),
                  title: Text(name),
                  subtitle: Text(
                    '${running ? 'Running' : 'Stopped'} · IN ${dirs['in']} · OUT ${dirs['out']}',
                  ),
                  trailing: const Icon(Icons.chevron_right, size: 32),
                  onTap: () async {
                    await Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) => CameraDetailScreen(
                          client: widget.client,
                          camera: c,
                        ),
                      ),
                    );
                    _load(force: true);
                  },
                ),
              );
            }),
          const SizedBox(height: 12),
          Text('History', style: Theme.of(context).textTheme.titleLarge),
          const SizedBox(height: 8),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: SegmentedButton<String>(
              segments: const [
                ButtonSegment(value: 'hour', label: Text('Hour')),
                ButtonSegment(value: 'day', label: Text('Day')),
                ButtonSegment(value: 'month', label: Text('Month')),
              ],
              selected: {_period},
              onSelectionChanged: (s) => _selectPeriod(s.first),
            ),
          ),
          const SizedBox(height: 12),
          Text('By vehicle type', style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 8),
          _ClassBars(totals: periodClasses, emptyText: 'No crossings recorded yet.'),
          if (timeline.isNotEmpty) ...[
            const SizedBox(height: 20),
            Text('Timeline', style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 8),
            SizedBox(
              height: 190,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: timeline.map((e) {
                  final h = maxTimeline == 0 ? 4.0 : (e.value / maxTimeline) * 110;
                  final bh = h < 4 ? 4.0 : (h > 110 ? 110.0 : h);
                  return Expanded(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 2),
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.end,
                        children: [
                          Text('${e.value}', style: const TextStyle(fontSize: 12)),
                          const SizedBox(height: 2),
                          Container(
                            height: bh,
                            decoration: BoxDecoration(
                              color: Theme.of(context).colorScheme.primary,
                              borderRadius: const BorderRadius.vertical(
                                  top: Radius.circular(4)),
                            ),
                          ),
                          const SizedBox(height: 4),
                          FittedBox(
                            child: Text(
                              _bucketLabel(e.key, data.period),
                              style: const TextStyle(fontSize: 12),
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                }).toList(),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _HomeData {
  final List<Map<String, dynamic>> cameras;
  final Map<String, List<Map<String, dynamic>>> today;
  final Map<String, List<Map<String, dynamic>>> counts;
  final String period;
  const _HomeData({
    required this.cameras,
    required this.today,
    required this.counts,
    required this.period,
  });
}

List<Map<String, dynamic>> _buckets(dynamic res) =>
    (((res as Map)['buckets'] as List?) ?? const [])
        .map((e) => (e as Map).cast<String, dynamic>())
        .toList();

List<Map<String, dynamic>> _flatten(
        Iterable<List<Map<String, dynamic>>> lists) =>
    [for (final l in lists) ...l];

List<MapEntry<String, int>> _timeline(_HomeData data) {
  final out = <String, int>{};
  for (final buckets in data.counts.values) {
    for (final b in buckets) {
      final key = b['period_start']?.toString() ?? '';
      if (key.isEmpty) continue;
      final counts = (b['counts'] as Map?)?.cast<String, dynamic>() ?? const {};
      final sum = counts.values
          .fold<int>(0, (a, v) => a + ((v as num?)?.toInt() ?? 0));
      out[key] = (out[key] ?? 0) + sum;
    }
  }
  final keys = out.keys.toList()..sort();
  final recent = keys.length > 12 ? keys.sublist(keys.length - 12) : keys;
  return [for (final k in recent) MapEntry(k, out[k]!)];
}

String _bucketLabel(String key, String period) {
  if (period == 'hour' && key.length >= 13) return key.substring(11, 13);
  if (key.length >= 10) return key.substring(5, 10);
  return key;
}

class _BigCount extends StatelessWidget {
  final String label;
  final int value;
  final IconData icon;
  final Color color;

  const _BigCount({
    required this.label,
    required this.value,
    required this.icon,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    return Card(
      color: color.withAlpha(28),
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: color, width: 2),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 16, horizontal: 8),
        child: Column(
          children: [
            Icon(icon, size: 40, color: color),
            const SizedBox(height: 4),
            Text(
              label,
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700, color: color),
            ),
            const SizedBox(height: 4),
            FittedBox(
              child: Text(
                '$value',
                style: TextStyle(
                  fontSize: 60,
                  fontWeight: FontWeight.w800,
                  color: color,
                  height: 1.1,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ClassBars extends StatelessWidget {
  final Map<String, int> totals;
  final String emptyText;
  const _ClassBars({required this.totals, required this.emptyText});

  @override
  Widget build(BuildContext context) {
    final entries = totals.entries.where((e) => e.value > 0).toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    if (entries.isEmpty) return Text(emptyText);
    final maxVal = entries.first.value;
    return Column(
      children: entries.map((e) {
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 5),
          child: Row(
            children: [
              Expanded(flex: 2, child: Text(friendlyClass(e.key))),
              Expanded(
                flex: 3,
                child: LinearProgressIndicator(
                  value: maxVal == 0 ? 0 : e.value / maxVal,
                  minHeight: 14,
                ),
              ),
              const SizedBox(width: 8),
              SizedBox(
                width: 44,
                child: Text(
                  '${e.value}',
                  textAlign: TextAlign.right,
                  style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
                ),
              ),
            ],
          ),
        );
      }).toList(),
    );
  }
}
