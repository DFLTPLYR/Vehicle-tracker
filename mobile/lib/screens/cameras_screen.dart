import 'dart:async';

import 'package:flutter/material.dart';

import '../api_client.dart';
import '../format.dart';
import 'add_camera_screen.dart';
import 'camera_detail_screen.dart';

/// Camera list from GET /api/v1/cameras.
class CamerasScreen extends StatefulWidget {
  final ApiClient client;
  const CamerasScreen({super.key, required this.client});

  @override
  State<CamerasScreen> createState() => _CamerasScreenState();
}

class _CamerasScreenState extends State<CamerasScreen> {
  List<Map<String, dynamic>>? _cams;
  Object? _error;
  bool _stale = false;
  bool _loading = false;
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

  Future<void> _load() async {
    if (_loading) return;
    _loading = true;
    try {
      final cams = (await widget.client.cameras()).cast<Map<String, dynamic>>();
      if (!mounted) return;
      setState(() {
        _cams = cams;
        _error = null;
        _stale = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        if (_cams == null) {
          _error = e;
        } else {
          _stale = true;
        }
      });
    } finally {
      _loading = false;
    }
  }

  Future<void> _addCamera() async {
    final added = await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (_) => AddCameraScreen(client: widget.client),
      ),
    );
    if (added == true) _load();
  }

  @override
  Widget build(BuildContext context) {
    final cams = _cams;
    if (cams == null && _error != null) {
      return RefreshIndicator(
        onRefresh: _load,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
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
              onPressed: _load,
              icon: const Icon(Icons.refresh),
              label: const Text('Try again'),
            ),
          ],
        ),
      );
    }
    if (cams == null) {
      return const Center(child: CircularProgressIndicator());
    }
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        children: [
          if (_stale)
            Card(
              margin: const EdgeInsets.all(12),
              color: Colors.red.shade50,
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Row(
                  children: [
                    Icon(Icons.cloud_off, color: Colors.red.shade700, size: 32),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        'Cannot reach the server. Status may be old.',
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
          if (cams.isEmpty)
            Padding(
              padding: const EdgeInsets.all(32),
              child: Column(
                children: [
                  Icon(Icons.videocam_off, size: 64, color: Colors.grey.shade600),
                  const SizedBox(height: 12),
                  const Text(
                    'No cameras set up yet. Add your first camera here.',
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 16),
                  FilledButton.icon(
                    onPressed: _addCamera,
                    icon: const Icon(Icons.add),
                    label: const Text('Add camera'),
                  ),
                ],
              ),
            )
          else ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 12, 12, 4),
              child: SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  onPressed: _addCamera,
                  icon: const Icon(Icons.add),
                  label: const Text('Add camera'),
                ),
              ),
            ),
          ],
          ...cams.map((c) {
            final running = c['running'] == true;
            return ListTile(
              leading: Icon(
                running ? Icons.videocam : Icons.videocam_off,
                size: 36,
                color: running ? Colors.green.shade700 : Colors.grey.shade600,
              ),
              title: Text(c['name']?.toString() ?? c['id'].toString()),
              subtitle: Text(running ? 'Running' : 'Stopped'),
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
                _load();
              },
            );
          }),
        ],
      ),
    );
  }
}
