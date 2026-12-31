import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import '../api_client.dart';
import '../mjpeg_view.dart';
import 'snapshots_screen.dart';

/// Per-camera view: live preview, live detections (WebSocket), counts,
/// recent crossing events, start/stop.
class CameraDetailScreen extends StatefulWidget {
  final ApiClient client;
  final Map<String, dynamic> camera;
  const CameraDetailScreen({super.key, required this.client, required this.camera});

  @override
  State<CameraDetailScreen> createState() => _CameraDetailScreenState();
}

class _CameraDetailScreenState extends State<CameraDetailScreen> {
  late Map<String, dynamic> _camera;
  String _period = 'hour';
  late Future<dynamic> _countsFuture;
  late Future<List<dynamic>> _eventsFuture;
  String? _actionError;
  bool _showLines = true;
  bool _showLinesKnown = false;

  @override
  void initState() {
    super.initState();
    _camera = widget.camera;
    _countsFuture = widget.client.counts(_camera['id'].toString(), _period);
    _eventsFuture = widget.client.events(_camera['id'].toString());
    _loadShowLines();
  }

  String get _id => _camera['id'].toString();
  bool get _running => _camera['running'] == true;

  Future<void> _loadShowLines() async {
    try {
      final v = await widget.client.showLines();
      if (mounted) {
        setState(() {
          _showLines = v;
          _showLinesKnown = true;
        });
      }
    } catch (_) {
      // Older server without /settings: leave default (line shown).
      if (mounted) setState(() => _showLinesKnown = true);
    }
  }

  Future<void> _toggleShowLines() async {
    setState(() => _actionError = null);
    try {
      final v = await widget.client.setShowLines(!_showLines);
      if (mounted) setState(() => _showLines = v);
    } catch (e) {
      if (mounted) setState(() => _actionError = e.toString());
    }
  }

  Future<void> _toggleRun() async {
    setState(() => _actionError = null);
    try {
      if (_running) {
        await widget.client.stopCamera(_id);
      } else {
        await widget.client.startCamera(_id);
      }
      final cams = await widget.client.cameras();
      final updated = cams
          .cast<Map<String, dynamic>>()
          .firstWhere((c) => c['id'].toString() == _id, orElse: () => _camera);
      if (!mounted) return;
      setState(() {
        _camera = updated;
        _countsFuture = widget.client.counts(_id, _period);
        _eventsFuture = widget.client.events(_id);
      });
    } catch (e) {
      if (mounted) setState(() => _actionError = e.toString());
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(_camera['name']?.toString() ?? _id),
        actions: [
          IconButton(
            tooltip: _showLines ? 'Hide counting line' : 'Show counting line',
            onPressed: _showLinesKnown ? _toggleShowLines : null,
            icon: Icon(_showLines ? Icons.visibility : Icons.visibility_off),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(12),
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(12),
            child: AspectRatio(
              aspectRatio: 16 / 9,
              child: Container(
                color: Colors.black,
                child: MjpegView(client: widget.client, cameraId: _id),
              ),
            ),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Chip(
                avatar: Icon(_running ? Icons.play_arrow : Icons.stop,
                    size: 16, color: _running ? Colors.green : Colors.red),
                label: Text('${_camera['status']} · '
                    '${((_camera['fps'] as num?) ?? 0).toStringAsFixed(1)} FPS'),
              ),
              const Spacer(),
              OutlinedButton.icon(
                onPressed: _toggleRun,
                icon: Icon(_running ? Icons.stop : Icons.play_arrow),
                label: Text(_running ? 'Stop' : 'Start'),
              ),
              const SizedBox(width: 8),
              OutlinedButton.icon(
                onPressed: () => Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => SnapshotsScreen(
                      client: widget.client,
                      cameraId: _id,
                    ),
                  ),
                ),
                icon: const Icon(Icons.photo_library_outlined),
                label: const Text('Saved'),
              ),
            ],
          ),
          if (_actionError != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(_actionError!, style: const TextStyle(color: Colors.red)),
            ),
          const SizedBox(height: 16),
          Text('Live detections', style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 8),
          _LiveDetections(client: widget.client, cameraId: _id),
          const SizedBox(height: 16),
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 8,
            runSpacing: 8,
            children: [
              Text('Counts', style: Theme.of(context).textTheme.titleMedium),
              SegmentedButton<String>(
                segments: const [
                  ButtonSegment(value: 'hour', label: Text('Hour')),
                  ButtonSegment(value: 'day', label: Text('Day')),
                  ButtonSegment(value: 'month', label: Text('Month')),
                ],
                selected: {_period},
                onSelectionChanged: (s) => setState(() {
                  _period = s.first;
                  _countsFuture = widget.client.counts(_id, _period);
                }),
              ),
            ],
          ),
          const SizedBox(height: 8),
          _CountsView(future: _countsFuture),
          const SizedBox(height: 16),
          Text('Recent crossings', style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 8),
          _EventsView(future: _eventsFuture),
          const SizedBox(height: 24),
        ],
      ),
    );
  }
}

/// WebSocket live detections: latest frame's detections as chips.
class _LiveDetections extends StatefulWidget {
  final ApiClient client;
  final String cameraId;
  const _LiveDetections({required this.client, required this.cameraId});

  @override
  State<_LiveDetections> createState() => _LiveDetectionsState();
}

class _LiveDetectionsState extends State<_LiveDetections> {
  WebSocketChannel? _channel;
  List<dynamic> _detections = const [];
  String? _error;
  int _seq = 0;

  @override
  void initState() {
    super.initState();
    _connect();
  }

  void _connect() {
    try {
      _channel = WebSocketChannel.connect(
        widget.client.config.wsUri('/api/v1/ws/cameras/${widget.cameraId}'),
      );
      _channel!.stream.listen(
        (raw) {
          try {
            final msg = jsonDecode(raw as String) as Map<String, dynamic>;
            if (!mounted) return;
            setState(() {
              _detections = ((msg['detections'] as List?) ?? const []).cast<dynamic>();
              _seq = (msg['frame_seq'] as num?)?.toInt() ?? _seq;
              _error = null;
            });
          } catch (_) {
            // Ignore malformed frames.
          }
        },
        onError: (e) {
          if (mounted) setState(() => _error = e.toString());
        },
        onDone: () {
          if (mounted) setState(() => _error = 'connection closed');
        },
      );
    } catch (e) {
      _error = e.toString();
    }
  }

  @override
  void dispose() {
    _channel?.sink.close();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_error != null && _detections.isEmpty) {
      return Text('Live feed unavailable: $_error');
    }
    if (_detections.isEmpty) {
      return Text('No vehicles in frame (seq $_seq)');
    }
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: _detections.map((d) {
        final m = (d as Map).cast<String, dynamic>();
        final conf = ((m['confidence'] as num?) ?? 0) * 100;
        return Chip(
          avatar: const Icon(Icons.directions_car, size: 16),
          label: Text('${m['class']} #${m['track_id']} · ${conf.toStringAsFixed(0)}%'),
        );
      }).toList(),
    );
  }
}

class _CountsView extends StatelessWidget {
  final Future<dynamic> future;
  const _CountsView({required this.future});

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<dynamic>(
      future: future,
      builder: (context, snap) {
        if (snap.connectionState == ConnectionState.waiting) {
          return const LinearProgressIndicator();
        }
        if (snap.hasError) return Text('Counts unavailable: ${snap.error}');
        final buckets = ((snap.data as Map)['buckets'] as List?) ?? const [];
        if (buckets.isEmpty) return const Text('No crossings recorded yet.');
        final totals = <String, int>{};
        for (final b in buckets) {
          final counts = ((b as Map)['counts'] as Map).cast<String, dynamic>();
          counts.forEach((k, v) => totals[k] = (totals[k] ?? 0) + ((v as num?)?.toInt() ?? 0));
        }
        final maxTotal = totals.values.fold<int>(0, (a, b) => a > b ? a : b);
        final totalAll = totals.values.fold<int>(0, (a, b) => a + b);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Total: $totalAll', style: const TextStyle(fontWeight: FontWeight.bold)),
            const SizedBox(height: 8),
            ...totals.entries.map(
              (e) => Padding(
                padding: const EdgeInsets.symmetric(vertical: 3),
                child: Row(
                  children: [
                    SizedBox(width: 90, child: Text(e.key)),
                    Expanded(
                      child: LinearProgressIndicator(
                        value: maxTotal == 0 ? 0 : e.value / maxTotal,
                        minHeight: 10,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text('${e.value}'),
                  ],
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

class _EventsView extends StatelessWidget {
  final Future<List<dynamic>> future;
  const _EventsView({required this.future});

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<List<dynamic>>(
      future: future,
      builder: (context, snap) {
        if (snap.connectionState == ConnectionState.waiting) {
          return const LinearProgressIndicator();
        }
        if (snap.hasError) return Text('Events unavailable: ${snap.error}');
        final events = snap.data ?? [];
        if (events.isEmpty) return const Text('None yet.');
        return Column(
          children: events.take(15).map((e) {
            final m = (e as Map).cast<String, dynamic>();
            return ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.route, size: 20),
              title: Text('${m['class']} · ${m['direction']}'),
              subtitle: Text('${m['occurred_at']}'),
              trailing: Text('#${m['tracking_id']}'),
            );
          }).toList(),
        );
      },
    );
  }
}
