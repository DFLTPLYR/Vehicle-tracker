import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../api_client.dart';
import '../format.dart';
import '../lazy_image.dart';
import '../snapshot_viewer.dart';

/// Gallery of saved per-vehicle pictures for one camera.
class SnapshotsScreen extends StatefulWidget {
  final ApiClient client;
  final String cameraId;
  const SnapshotsScreen({super.key, required this.client, required this.cameraId});

  @override
  State<SnapshotsScreen> createState() => _SnapshotsScreenState();
}

class _SnapshotsScreenState extends State<SnapshotsScreen> {
  final List<Map<String, dynamic>> _items = [];
  final Map<String, Future<Uint8List>> _cache = {};
  int _offset = 0;
  int _total = 0;
  bool _loading = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _loadMore();
  }

  Future<void> _loadMore() async {
    if (_loading) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final page = await widget.client.snapshots(widget.cameraId, offset: _offset);
      final list = ((page['snapshots'] as List?) ?? const [])
          .cast<Map<String, dynamic>>();
      if (!mounted) return;
      setState(() {
        _items.addAll(list);
        _total = (page['total'] as num?)?.toInt() ?? _items.length;
        _offset += list.length;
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

  Future<Uint8List> _bytes(Map<String, dynamic> item) =>
      _bytesByUrl(item['url'].toString());

  void _open(Map<String, dynamic> item) {
    final when = friendlyTime(item['captured_at']?.toString());
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => SnapshotViewer(
          image: _bytes(item),
          title: when.isEmpty ? 'Saved picture' : when,
          subtitle: item['filename']?.toString() ?? '',
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Saved pictures')),
      body: _error != null && _items.isEmpty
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
                  onPressed: _loadMore,
                  icon: const Icon(Icons.refresh),
                  label: const Text('Try again'),
                ),
              ],
            )
          : Column(
              children: [
                Expanded(
                  child: _items.isEmpty && !_loading
                      ? const Center(
                          child: Padding(
                            padding: EdgeInsets.all(24),
                            child: Text(
                              'No saved pictures yet.',
                              textAlign: TextAlign.center,
                            ),
                          ),
                        )
                      : GridView.builder(
                          padding: const EdgeInsets.all(10),
                          cacheExtent: 0,
                          gridDelegate:
                              const SliverGridDelegateWithFixedCrossAxisCount(
                            crossAxisCount: 2,
                            crossAxisSpacing: 10,
                            mainAxisSpacing: 10,
                            childAspectRatio: 0.85,
                          ),
                          itemCount: _items.length,
                          itemBuilder: (context, i) {
                            final item = _items[i];
                            final when = friendlyTime(item['captured_at']?.toString());
                            return GestureDetector(
                              key: ValueKey(item['url'].toString()),
                              onTap: () => _open(item),
                              child: ClipRRect(
                                borderRadius: BorderRadius.circular(10),
                                child: Stack(
                                  fit: StackFit.expand,
                                  children: [
                                    LazySnapshotImage(
                                      url: item['url'].toString(),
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
                                        child: Text(
                                          when.isEmpty ? 'Saved picture' : when,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(
                                            color: Colors.white,
                                            fontSize: 14,
                                            fontWeight: FontWeight.w600,
                                          ),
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
                if (_items.length < _total || _loading)
                  Padding(
                    padding: const EdgeInsets.all(12),
                    child: FilledButton(
                      onPressed: _loading ? null : _loadMore,
                      child: Text(_loading
                          ? 'Loading…'
                          : 'Show more (${_items.length} of $_total)'),
                    ),
                  ),
              ],
            ),
    );
  }
}
