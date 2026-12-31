import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../api_client.dart';
import '../lazy_image.dart';

/// App-wide gallery of saved per-vehicle snapshots across all cameras, with
/// a per-camera filter. When [fixedCameraId] is given it only shows that
/// camera (the camera detail "Saved" button reuses this).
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
        _error = e.toString();
        _loading = false;
      });
    }
  }

  Future<Uint8List> _bytesByUrl(String url) =>
      _cache.putIfAbsent(url, () => widget.client.snapshotBytes(url));

  Future<Uint8List> _bytes(_GalleryEntry e) =>
      _bytesByUrl(e.item['url'].toString());

  void _open(_GalleryEntry e) {
    showDialog<void>(
      context: context,
      builder: (_) => Dialog(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            FutureBuilder<Uint8List>(
              future: _bytes(e),
              builder: (context, snap) {
                if (snap.hasData) return Image.memory(snap.data!, fit: BoxFit.contain);
                if (snap.hasError) return Padding(padding: const EdgeInsets.all(24), child: Text('${snap.error}'));
                return const Padding(padding: EdgeInsets.all(32), child: CircularProgressIndicator());
              },
            ),
            Padding(
              padding: const EdgeInsets.all(12),
              child: Text(
                '${e.cameraId}\n${e.item['captured_at'] ?? ''}\n${e.item['filename']}',
                textAlign: TextAlign.center,
              ),
            ),
          ],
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
          child: _error != null
              ? Center(child: Text('Could not load gallery:\n$_error', textAlign: TextAlign.center))
              : RefreshIndicator(
                  onRefresh: _load,
                  child: _entries.isEmpty && !_loading
                      ? ListView(
                          children: const [
                            Padding(
                              padding: EdgeInsets.all(32),
                              child: Text(
                                'No snapshots yet.\nEnable save_snapshots on the server and wait for vehicles.',
                                textAlign: TextAlign.center,
                              ),
                            )
                          ],
                        )
                      : GridView.builder(
                          padding: const EdgeInsets.all(8),
                          cacheExtent: 0,
                          gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                            crossAxisCount: 3,
                            crossAxisSpacing: 6,
                            mainAxisSpacing: 6,
                          ),
                          itemCount: _entries.length,
                          itemBuilder: (context, i) {
                            final e = _entries[i];
                            return GestureDetector(
                              key: ValueKey(e.item['url'].toString()),
                              onTap: () => _open(e),
                              child: Stack(
                                fit: StackFit.expand,
                                children: [
                                  LazySnapshotImage(
                                    url: e.item['url'].toString(),
                                    loader: _bytesByUrl,
                                  ),
                                  if (widget.fixedCameraId == null)
                                    Positioned(
                                      left: 4,
                                      bottom: 4,
                                      child: Container(
                                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                        decoration: BoxDecoration(
                                          color: Colors.black54,
                                          borderRadius: BorderRadius.circular(4),
                                        ),
                                        child: Text(e.cameraId, style: const TextStyle(fontSize: 10)),
                                      ),
                                    ),
                                ],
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
