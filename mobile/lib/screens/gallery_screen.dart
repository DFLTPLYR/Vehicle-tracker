import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../api_client.dart';
import '../format.dart';
import '../lazy_image.dart';
import '../snapshot_viewer.dart';

/// App-wide gallery of saved per-vehicle pictures across all cameras, with
/// a per-camera filter. When [fixedCameraId] is given it only shows that
/// camera.
class GalleryScreen extends StatefulWidget {
  final ApiClient client;
  final String? fixedCameraId;
  const GalleryScreen({super.key, required this.client, this.fixedCameraId});

  @override
  State<GalleryScreen> createState() => _GalleryScreenState();
}

class _GalleryEntry {
  final String cameraId;
  final Map<String, dynamic> item;
  const _GalleryEntry(this.cameraId, this.item);
}

class _GalleryScreenState extends State<GalleryScreen> {
  final List<_GalleryEntry> _entries = [];
  final Map<String, Future<Uint8List>> _cache = {};
  List<Map<String, dynamic>> _cameras = [];
  String _filter = '*'; // '*' = all cameras
  bool _loading = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final cams = widget.fixedCameraId != null
          ? [
              {'id': widget.fixedCameraId, 'name': widget.fixedCameraId}
            ]
          : (await widget.client.cameras()).cast<Map<String, dynamic>>();
      final entries = <_GalleryEntry>[];
      for (final c in cams) {
        final id = c['id'].toString();
        if (_filter != '*' && _filter != id) continue;
        final page = await widget.client.snapshots(id, limit: 120);
        final list = ((page['snapshots'] as List?) ?? const [])
            .cast<Map<String, dynamic>>();
        for (final s in list) {
          entries.add(_GalleryEntry(id, s));
        }
      }
      entries.sort((a, b) {
        final sa = a.item['captured_at']?.toString() ?? a.item['filename'].toString();
        final sb = b.item['captured_at']?.toString() ?? b.item['filename'].toString();
        return sb.compareTo(sa);
      });
      if (!mounted) return;
      setState(() {
        _cameras = cams;
        _entries
          ..clear()
          ..addAll(entries);
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = friendlyError(e);
        _loading = false;
      });
    }
  }

  Future<Uint8List> _bytesByUrl(String url) =>
      _cache.putIfAbsent(url, () => widget.client.snapshotBytes(url));

  Future<Uint8List> _bytes(_GalleryEntry e) =>
      _bytesByUrl(e.item['url'].toString());

  String _cameraName(String id) {
    for (final c in _cameras) {
      if (c['id'].toString() == id) {
        return c['name']?.toString() ?? id;
      }
    }
    return id;
  }

  void _open(_GalleryEntry e) {
    final when = friendlyTime(e.item['captured_at']?.toString());
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => SnapshotViewer(
          image: _bytes(e),
          title: when.isEmpty ? 'Saved picture' : when,
          subtitle: _cameraName(e.cameraId),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        if (widget.fixedCameraId == null && _cameras.length > 1)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  FilterChip(
                    label: const Text('All'),
                    selected: _filter == '*',
                    onSelected: (_) {
                      setState(() => _filter = '*');
                      _load();
                    },
                  ),
                  const SizedBox(width: 8),
                  ..._cameras.map((c) {
                    final id = c['id'].toString();
                    return Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: FilterChip(
                        label: Text(c['name']?.toString() ?? id),
                        selected: _filter == id,
                        onSelected: (_) {
                          setState(() => _filter = id);
                          _load();
                        },
                      ),
                    );
                  }),
                ],
              ),
            ),
          ),
        Expanded(
          child: _error != null && _entries.isEmpty
              ? ListView(
                  padding: const EdgeInsets.all(24),
                  children: [
                    const SizedBox(height: 24),
                    Icon(Icons.cloud_off, size: 64, color: Colors.grey.shade600),
                    const SizedBox(height: 12),
                    Text(
                      _error!,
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
                )
              : RefreshIndicator(
                  onRefresh: _load,
                  child: _entries.isEmpty && !_loading
                      ? ListView(
                          physics: const AlwaysScrollableScrollPhysics(),
                          children: const [
                            Padding(
                              padding: EdgeInsets.all(32),
                              child: Text(
                                'No saved pictures yet.',
                                textAlign: TextAlign.center,
                              ),
                            )
                          ],
                        )
                      : GridView.builder(
                          physics: const AlwaysScrollableScrollPhysics(),
                          padding: const EdgeInsets.all(10),
                          cacheExtent: 0,
                          gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                            crossAxisCount: 2,
                            crossAxisSpacing: 10,
                            mainAxisSpacing: 10,
                            childAspectRatio: 0.85,
                          ),
                          itemCount: _entries.length,
                          itemBuilder: (context, i) {
                            final e = _entries[i];
                            final when = friendlyTime(e.item['captured_at']?.toString());
                            return GestureDetector(
                              key: ValueKey(e.item['url'].toString()),
                              onTap: () => _open(e),
                              child: ClipRRect(
                                borderRadius: BorderRadius.circular(10),
                                child: Stack(
                                  fit: StackFit.expand,
                                  children: [
                                    LazySnapshotImage(
                                      url: e.item['url'].toString(),
                                      loader: _bytesByUrl,
                                    ),
                                    Positioned(
                                      left: 0,
                                      right: 0,
                                      bottom: 0,
                                      child: Container(
                                        padding: const EdgeInsets.symmetric(
                                            horizontal: 8, vertical: 6),
                                        color: Colors.black54,
                                        child: Column(
                                          crossAxisAlignment: CrossAxisAlignment.start,
                                          children: [
                                            Text(
                                              when.isEmpty ? 'Saved picture' : when,
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: const TextStyle(
                                                color: Colors.white,
                                                fontSize: 14,
                                                fontWeight: FontWeight.w600,
                                              ),
                                            ),
                                            if (widget.fixedCameraId == null)
                                              Text(
                                                _cameraName(e.cameraId),
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: const TextStyle(
                                                  color: Colors.white70,
                                                  fontSize: 13,
                                                ),
                                              ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            );
                          },
                        ),
                ),
        ),
        if (_loading) const LinearProgressIndicator(),
      ],
    );
  }
}
