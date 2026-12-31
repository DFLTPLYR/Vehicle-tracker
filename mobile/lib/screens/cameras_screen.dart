import 'package:flutter/material.dart';

import '../api_client.dart';
import 'camera_detail_screen.dart';

/// Camera list from GET /api/v1/cameras.
class CamerasScreen extends StatefulWidget {
  final ApiClient client;
  const CamerasScreen({super.key, required this.client});

  @override
  State<CamerasScreen> createState() => _CamerasScreenState();
}

class _CamerasScreenState extends State<CamerasScreen> {
  late Future<List<dynamic>> _future;

  @override
  void initState() {
    super.initState();
    _future = widget.client.cameras();
  }

  void _reload() => setState(() => _future = widget.client.cameras());

  @override
  Widget build(BuildContext context) {
    return RefreshIndicator(
      onRefresh: () async {
        _reload();
        await _future;
      },
      child: FutureBuilder<List<dynamic>>(
        future: _future,
        builder: (context, snap) {
          if (snap.connectionState == ConnectionState.waiting) {
            return const Center(child: CircularProgressIndicator());
          }
          if (snap.hasError) {
            return ListView(
              padding: const EdgeInsets.all(24),
              children: [
                const Icon(Icons.cloud_off, size: 48),
                const SizedBox(height: 12),
                Text('Could not reach the server.\n${snap.error}',
                    textAlign: TextAlign.center),
                const SizedBox(height: 8),
                const Text('Check the URL/token in settings (gear icon).',
                    textAlign: TextAlign.center),
                const SizedBox(height: 16),
                FilledButton(onPressed: _reload, child: const Text('Retry')),
              ],
            );
          }
          final cams = snap.data ?? [];
          if (cams.isEmpty) {
            return const Center(child: Text('No cameras configured on the server.'));
          }
          return ListView.separated(
            itemCount: cams.length,
            separatorBuilder: (_, __) => const Divider(height: 1),
            itemBuilder: (context, i) {
              final c = (cams[i] as Map).cast<String, dynamic>();
              final running = c['running'] == true;
              final fps = (c['fps'] as num?)?.toStringAsFixed(1) ?? '0';
              final ms = (c['inference_ms'] as num?)?.round() ?? 0;
              return ListTile(
                leading: Icon(
                  running ? Icons.videocam : Icons.videocam_off,
                  color: running ? Colors.green : Colors.grey,
                ),
                title: Text(c['name']?.toString() ?? c['id'].toString()),
                subtitle: Text(
                    '${c['status']} · $fps FPS · ${ms}ms · ${c['source_type']}'),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => CameraDetailScreen(
                      client: widget.client,
                      camera: c,
                    ),
                  ),
                ),
              );
            },
          );
        },
      ),
    );
  }
}
