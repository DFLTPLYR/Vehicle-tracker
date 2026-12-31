import 'dart:async';

import 'package:flutter/material.dart';

import '../api_client.dart';

/// Analytics dashboard: totals per vehicle class, per-camera breakdown and a
/// simple per-hour/day/month timeline, built from /api/v1/cameras/{id}/counts.
class DashboardScreen extends StatefulWidget {
  final ApiClient client;
  const DashboardScreen({super.key, required this.client});

  @override
  State<DashboardScreen> createState() => _DashboardScreenState();
}

class _DashboardScreenState extends State<DashboardScreen> {
  String _period = 'hour';
  _DashboardData? _data;
  Object? _error;
  bool _loading = true;
  int _requestId = 0;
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

  Future<_DashboardData> _fetch(String period) async {
    final cams = (await widget.client.cameras()).cast<Map<String, dynamic>>();
    final counts = <String, List<Map<String, dynamic>>>{};
    for (final c in cams) {
      final id = c['id'].toString();
      final res = await widget.client.counts(id, period);
      final buckets = (((res as Map)['buckets'] as List?) ?? const [])
          .map((e) => (e as Map).cast<String, dynamic>())
          .toList();
      counts[id] = buckets;
    }
    return _DashboardData(cameras: cams, counts: counts, period: period);
  }

  Future<void> _load() async {
    final id = ++_requestId;
    final period = _period;
    try {
      final data = await _fetch(period);
      if (!mounted || id != _requestId) return;
      setState(() {
        _data = data;
        _error = null;
        _loading = false;
      });
    } catch (e) {
      if (!mounted || id != _requestId) return;
      // Keep showing the last good data on a transient poll failure.
      if (_data == null) {
        setState(() {
          _error = e;
          _loading = false;
        });
      }
    }
  }

  void _selectPeriod(String period) {
    setState(() {
      _period = period;
      _data = null;
      _error = null;
      _loading = true;
    });
    _load();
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
          const Icon(Icons.cloud_off, size: 48),
          const SizedBox(height: 12),
          Text('Could not load analytics.\n$_error', textAlign: TextAlign.center),
          const SizedBox(height: 16),
          FilledButton(
            onPressed: () {
              setState(() {
                _loading = true;
                _error = null;
              });
              _load();
            },
            child: const Text('Retry'),
          ),
        ],
      );
    }
    final data = _data!;
    final classes = _totalsByClass(data);
        final totalAll = classes.values.fold<int>(0, (a, b) => a + b);
        final timeline = _timeline(data);
        final maxTimeline = timeline.values.fold<int>(0, (a, b) => a > b ? a : b);

        return RefreshIndicator(
          onRefresh: _load,
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 8,
                runSpacing: 8,
                children: [
                  Text('Analytics', style: Theme.of(context).textTheme.titleLarge),
                  SegmentedButton<String>(
                    segments: const [
                      ButtonSegment(value: 'hour', label: Text('Hour')),
                      ButtonSegment(value: 'day', label: Text('Day')),
                      ButtonSegment(value: 'month', label: Text('Month')),
                    ],
                    selected: {_period},
                    onSelectionChanged: (s) => _selectPeriod(s.first),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text('Total crossings', style: TextStyle(color: Colors.white70)),
                      const SizedBox(height: 4),
                      Text('$totalAll', style: Theme.of(context).textTheme.displayMedium),
                      Text('across ${data.cameras.length} camera(s) · '
                          '$_period buckets'),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 16),
              Text('By vehicle class', style: Theme.of(context).textTheme.titleMedium),
              const SizedBox(height: 8),
              if (totalAll == 0)
                const Text('No crossings recorded yet.')
              else
                ...classes.entries.map((e) {
                  final maxVal = classes.values.fold<int>(0, (a, b) => a > b ? a : b);
                  return Padding(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    child: Row(
                      children: [
                        SizedBox(width: 100, child: Text(e.key)),
                        Expanded(
                          child: LinearProgressIndicator(
                            value: maxVal == 0 ? 0 : e.value / maxVal,
                            minHeight: 10,
                          ),
                        ),
                        const SizedBox(width: 8),
                        SizedBox(width: 32, child: Text('${e.value}', textAlign: TextAlign.right)),
                      ],
                    ),
                  );
                }),
              if (timeline.isNotEmpty) ...[
                const SizedBox(height: 20),
                Text('Timeline', style: Theme.of(context).textTheme.titleMedium),
                const SizedBox(height: 8),
                SizedBox(
                  height: 140,
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: timeline.entries.map((e) {
                      final h = maxTimeline == 0 ? 4.0 : (e.value / maxTimeline) * 100;
                      final label = e.key.length >= 13
                          ? e.key.substring(5, 13).replaceAll('T', ' ')
                          : e.key;
                      return Expanded(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 2),
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.end,
                            children: [
                              Text('${e.value}', style: const TextStyle(fontSize: 10)),
                              const SizedBox(height: 2),
                              Container(
                                height: h.clamp(4, 100),
                                decoration: BoxDecoration(
                                  color: Theme.of(context).colorScheme.primary,
                                  borderRadius: const BorderRadius.vertical(top: Radius.circular(4)),
                                ),
                              ),
                              const SizedBox(height: 2),
                              FittedBox(
                                child: Text(label, style: const TextStyle(fontSize: 9)),
                              ),
                            ],
                          ),
                        ),
                      );
                    }).toList(),
                  ),
                ),
              ],
              const SizedBox(height: 20),
              Text('Cameras', style: Theme.of(context).textTheme.titleMedium),
              const SizedBox(height: 8),
              ...data.cameras.map((c) {
                final id = c['id'].toString();
                final buckets = data.counts[id] ?? const [];
                final byClass = _totalsByClass(_DashboardData(
                  cameras: const [],
                  counts: {id: buckets},
                  period: data.period,
                ));
                final camTotal = byClass.values.fold<int>(0, (a, b) => a + b);
                final running = c['running'] == true;
                return Card(
                  margin: const EdgeInsets.only(bottom: 8),
                  child: ListTile(
                    leading: Icon(
                      running ? Icons.videocam : Icons.videocam_off,
                      color: running ? Colors.green : Colors.grey,
                    ),
                    title: Text(c['name']?.toString() ?? id),
                    subtitle: Text(byClass.entries
                        .where((e) => e.value > 0)
                        .map((e) => '${e.key}: ${e.value}')
                        .join(' · ')),
                    trailing: Text('$camTotal', style: Theme.of(context).textTheme.titleLarge),
                  ),
                );
              }),
            ],
          ),
        );
  }
}

class _DashboardData {
  final List<Map<String, dynamic>> cameras;
  final Map<String, List<Map<String, dynamic>>> counts;
  final String period;
  const _DashboardData({required this.cameras, required this.counts, required this.period});
}

Map<String, int> _totalsByClass(_DashboardData data) {
  final totals = <String, int>{'car': 0, 'motorcycle': 0, 'bus': 0, 'truck': 0};
  for (final buckets in data.counts.values) {
    for (final b in buckets) {
      final counts = (b['counts'] as Map?)?.cast<String, dynamic>() ?? const {};
      counts.forEach((k, v) => totals[k] = (totals[k] ?? 0) + ((v as num?)?.toInt() ?? 0));
    }
  }
  return totals;
}

Map<String, int> _timeline(_DashboardData data) {
  final out = <String, int>{};
  for (final buckets in data.counts.values) {
    for (final b in buckets) {
      final key = b['period_start']?.toString() ?? '';
      if (key.isEmpty) continue;
      final counts = (b['counts'] as Map?)?.cast<String, dynamic>() ?? const {};
      final sum = counts.values.fold<int>(0, (a, v) => a + ((v as num?)?.toInt() ?? 0));
      out[key] = (out[key] ?? 0) + sum;
    }
  }
  final keys = out.keys.toList()..sort();
  return {for (final k in keys) k: out[k]!};
}
