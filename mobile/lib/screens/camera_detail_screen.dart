import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import '../api_client.dart';
import '../format.dart';
import '../mjpeg_view.dart';
import 'lines_screen.dart';
import 'snapshots_screen.dart';

/// Per-camera view: live preview, what is in view now, today's count,
/// recent crossings, start/stop.
class CameraDetailScreen extends StatefulWidget {
  final ApiClient client;
  final Map<String, dynamic> camera;
  const CameraDetailScreen({super.key, required this.client, required this.camera});

  @override
  State<CameraDetailScreen> createState() => _CameraDetailScreenState();
}

class _CameraDetailScreenState extends State<CameraDetailScreen> {
  late Map<String, dynamic> _camera;
  late Future<dynamic> _countsFuture;
  late Future<List<dynamic>> _eventsFuture;
  String? _actionError;
  bool _showLines = true;
  bool _showLinesKnown = false;

  @override
  void initState() {
    super.initState();
    _camera = widget.camera;
    _refreshData();
    _loadShowLines();
  }

  String get _id => _camera['id'].toString();
  bool get _running => _camera['running'] == true;

  void _refreshData() {
    _countsFuture = widget.client.counts(_id, 'day', from: manilaTodayStartIso());
    _eventsFuture = widget.client.events(_id);
  }

  Future<void> _refresh() async {
    setState(() {
      _actionError = null;
      _refreshData();
    });
    try {
      await Future.wait<dynamic>([_countsFuture, _eventsFuture]);
    } catch (_) {
      // The widgets below show their own friendly error state.
    }
  }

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
      if (mounted) setState(() => _actionError = friendlyError(e));
    }
  }

  Future<void> _toggleRun() async {
    if (_running) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Stop this camera?'),
          content: const Text('Cars will not be counted while the camera is stopped.'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Keep running'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Stop camera'),
            ),
          ],
        ),
      );
      if (ok != true || !mounted) return;
    }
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
        _refreshData();
      });
    } catch (e) {
      if (mounted) setState(() => _actionError = friendlyError(e));
    }
  }

  Future<void> _deleteCamera() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete this camera?'),
        content: const Text(
          'This removes the camera and stops counting it. Saved pictures and past counts stay on the server.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: FilledButton.styleFrom(
              backgroundColor: Colors.red.shade700,
            ),
            child: const Text('Delete camera'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _actionError = null);
    try {
      await widget.client.deleteCamera(_id);
      if (!mounted) return;
      Navigator.pop(context, true);
    } catch (e) {
      if (mounted) setState(() => _actionError = friendlyError(e));
    }
  }

  void _openFullscreen() {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => _FullscreenPreview(
          client: widget.client,
          cameraId: _id,
          cameraName: _camera['name']?.toString() ?? _id,
        ),
      ),
    );
  }

  void _openSnapshots() {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => SnapshotsScreen(
          client: widget.client,
          cameraId: _id,
        ),
      ),
    );
  }

  void _openLines() {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => LineEditorScreen(
          client: widget.client,
          cameraId: _id,
          cameraName: _camera['name']?.toString() ?? _id,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(_camera['name']?.toString() ?? _id),
        actions: [
          IconButton(
            tooltip: 'Refresh',
            onPressed: _refresh,
            icon: const Icon(Icons.refresh),
          ),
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
          Semantics(
            button: true,
            label: 'Live camera. Tap to watch full screen.',
            child: GestureDetector(
              onTap: _openFullscreen,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(12),
                child: AspectRatio(
                  aspectRatio: 16 / 9,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      Container(
                        color: Colors.black,
                        child: MjpegView(client: widget.client, cameraId: _id),
                      ),
                      Positioned(
                        right: 8,
                        bottom: 8,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 8, vertical: 4),
                          decoration: BoxDecoration(
                            color: Colors.black54,
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: const Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(Icons.fullscreen, color: Colors.white, size: 20),
                              SizedBox(width: 4),
                              Text(
                                'Tap to enlarge',
                                style: TextStyle(color: Colors.white, fontSize: 13),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Chip(
                avatar: Icon(
                  _running ? Icons.play_arrow : Icons.stop,
                  size: 20,
                  color: _running ? Colors.green.shade700 : Colors.red.shade700,
                ),
                label: Text(_running ? 'Running' : 'Stopped'),
              ),
              FilledButton.icon(
                onPressed: _openFullscreen,
                icon: const Icon(Icons.fullscreen),
                label: const Text('Full screen'),
              ),
              OutlinedButton.icon(
                onPressed: _openSnapshots,
                icon: const Icon(Icons.photo_library_outlined),
                label: const Text('Saved pictures'),
              ),
              OutlinedButton.icon(
                onPressed: _openLines,
                icon: const Icon(Icons.tune),
                label: const Text('Edit lines'),
              ),
              OutlinedButton.icon(
                onPressed: _toggleRun,
                icon: Icon(_running ? Icons.stop : Icons.play_arrow),
                label: Text(_running ? 'Stop camera' : 'Start camera'),
              ),
              OutlinedButton.icon(
                onPressed: _deleteCamera,
                icon: Icon(Icons.delete_outline, color: Colors.red.shade700),
                label: Text(
                  'Delete camera',
                  style: TextStyle(color: Colors.red.shade700),
                ),
              ),
            ],
          ),
          if (_actionError != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                _actionError!,
                style: TextStyle(color: Colors.red.shade800, fontSize: 16),
              ),
            ),
          const SizedBox(height: 16),
          Text('On camera now', style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 8),
          _LiveDetections(client: widget.client, cameraId: _id),
          const SizedBox(height: 16),
          Text("Today's cars", style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 8),
          _CountsView(future: _countsFuture),
          const SizedBox(height: 16),
          Text('Recent cars', style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 8),
          _EventsView(future: _eventsFuture),
          const SizedBox(height: 24),
        ],
      ),
    );
  }
}

class _FullscreenPreview extends StatefulWidget {
  final ApiClient client;
  final String cameraId;
  final String cameraName;

  const _FullscreenPreview({
    required this.client,
    required this.cameraId,
    required this.cameraName,
  });

  @override
  State<_FullscreenPreview> createState() => _FullscreenPreviewState();
}

class _FullscreenPreviewState extends State<_FullscreenPreview> {
  @override
  void initState() {
    super.initState();
    // shortcut: the screen can sleep while watching; add wakelock_plus if
    // owners want to leave this view open for hours.
    SystemChrome.setPreferredOrientations(const [
      DeviceOrientation.landscapeLeft,
      DeviceOrientation.landscapeRight,
    ]);
  }

  @override
  void dispose() {
    SystemChrome.setPreferredOrientations(const []);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        title: Text(widget.cameraName),
      ),
      body: InteractiveViewer(
        minScale: 1,
        maxScale: 4,
        child: Center(
          child: AspectRatio(
            aspectRatio: 16 / 9,
            child: MjpegView(client: widget.client, cameraId: widget.cameraId),
          ),
        ),
      ),
    );
  }
}

/// WebSocket live detections: latest frame's vehicles as plain chips.
class _LiveDetections extends StatefulWidget {
  final ApiClient client;
  final String cameraId;
  const _LiveDetections({required this.client, required this.cameraId});

  @override
  State<_LiveDetections> createState() => _LiveDetectionsState();
}

class _LiveDetectionsState extends State<_LiveDetections> {
  WebSocketChannel? _channel;
  Timer? _retry;
  List<dynamic> _detections = const [];
  String? _error;
  bool _disposed = false;

  @override
  void initState() {
    super.initState();
    _connect();
  }

  void _connect() {
    _retry?.cancel();
    try {
      final channel = WebSocketChannel.connect(
        widget.client.config.wsUri('/api/v1/ws/cameras/${widget.cameraId}'),
      );
      _channel = channel;
      channel.stream.listen(
        (raw) {
          try {
            final msg = jsonDecode(raw as String) as Map<String, dynamic>;
            if (!mounted) return;
            setState(() {
              _detections =
                  ((msg['detections'] as List?) ?? const []).cast<dynamic>();
              _error = null;
            });
          } catch (_) {
            // Ignore malformed frames.
          }
        },
        onError: (_) => _scheduleReconnect('Connection problem. Retrying…'),
        onDone: () => _scheduleReconnect('Connection closed. Retrying…'),
        cancelOnError: true,
      );
    } catch (_) {
      _scheduleReconnect('Cannot connect. Retrying…');
    }
  }

  void _scheduleReconnect(String reason) {
    if (_disposed || !mounted) return;
    setState(() => _error = reason);
    _channel?.sink.close();
    _channel = null;
    _retry?.cancel();
    _retry = Timer(const Duration(seconds: 3), () {
      if (mounted && !_disposed) _connect();
    });
  }

  @override
  void dispose() {
    _disposed = true;
    _retry?.cancel();
    _channel?.sink.close();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_detections.isEmpty) {
      if (_error != null) return Text(_error!);
      return const Text('No cars in front of the camera right now.');
    }
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: _detections.map((d) {
        final m = (d as Map).cast<String, dynamic>();
        return Chip(
          avatar: const Icon(Icons.directions_car, size: 20),
          label: Text(friendlyClass(m['class']?.toString())),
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
        if (snap.hasError) {
          return Text('Counts are not available. ${friendlyError(snap.error!)}');
        }
        final buckets = ((snap.data as Map)['buckets'] as List?) ?? const [];
        final dirs = countDirections(buckets);
        final total = dirs['in']! + dirs['out']!;
        if (total == 0) return const Text('No cars counted yet today.');
        final classes = totalsByClass(buckets).entries
            .where((e) => e.value > 0)
            .toList()
          ..sort((a, b) => b.value.compareTo(a.value));
        final maxVal = classes.first.value;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'IN ${dirs['in']} · OUT ${dirs['out']}',
              style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 8),
            ...classes.map((e) => Padding(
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
                          style: const TextStyle(
                              fontSize: 18, fontWeight: FontWeight.w600),
                        ),
                      ),
                    ],
                  ),
                )),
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
        if (snap.hasError) {
          return Text('Recent cars are not available. ${friendlyError(snap.error!)}');
        }
        final events = snap.data ?? [];
        if (events.isEmpty) return const Text('No cars counted yet.');
        return Column(
          children: events.take(15).map((e) {
            final m = (e as Map).cast<String, dynamic>();
            final dir = friendlyDirection(m['direction']?.toString());
            final what = friendlyClass(m['class']?.toString());
            final verb = dir == 'IN'
                ? 'went in'
                : dir == 'OUT'
                    ? 'went out'
                    : 'passed';
            final when = friendlyTime(m['occurred_at']?.toString());
            return ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(
                dir == 'IN'
                    ? Icons.login
                    : dir == 'OUT'
                        ? Icons.logout
                        : Icons.route,
                size: 30,
                color: dir == 'IN' ? Colors.green.shade700 : Colors.orange.shade800,
              ),
              title: Text('$what $verb'),
              subtitle: Text(when),
            );
          }).toList(),
        );
      },
    );
  }
}
