import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../api_client.dart';
import '../lazy_image.dart';

/// Gallery of saved per-vehicle snapshots for one camera.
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
        _error = e.toString();
        _loading = false;
      });
    }
  }

  Future<Uint8List> _bytesByUrl(String url) =>
      _cache.putIfAbsent(url, () => widget.client.snapshotBytes(url));

  Future<Uint8List> _bytes(Map<String, dynamic> item) =>
      _bytesByUrl(item['url'].toString());

  void _open(Map<String, dynamic> item) {
    showDialog<void>(
      context: context,
      builder: (_) => Dialog(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            FutureBuilder<Uint8List>(
              future: _bytes(item),
              builder: (context, snap) {
                if (snap.hasData) return Image.memory(snap.data!, fit: BoxFit.contain);
                return const Padding(
                  padding: EdgeInsets.all(32),
                  child: CircularProgressIndicator(),
                );
              },
            ),
            Padding(
              padding: const EdgeInsets.all(12),
              child: Text(
                '${item['captured_at'] ?? ''}\n${item['filename']}',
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
    return Scaffold(
      appBar: AppBar(title: Text('Saved (${widget.cameraId})')),
      body: _error != null && _items.isEmpty
          ? Center(child: Text('Could not load snapshots:\n$_error', textAlign: TextAlign.center))
          : Column(
              children: [
                Expanded(
                  child: _items.isEmpty && !_loading
                      ? const Center(child: Text('No snapshots saved yet.\nEnable save_snapshots on the server.'))
                      : GridView.builder(
                          padding: const EdgeInsets.all(8),
                          cacheExtent: 0,
                          gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                            crossAxisCount: 3,
                            crossAxisSpacing: 6,
                            mainAxisSpacing: 6,
                          ),
                          itemCount: _items.length,
                          itemBuilder: (context, i) {
                            final item = _items[i];
                            return GestureDetector(
                              key: ValueKey(item['url'].toString()),
                              onTap: () => _open(item),
                              child: LazySnapshotImage(
                                url: item['url'].toString(),
                                loader: _bytesByUrl,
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
                      child: Text(_loading ? 'Loading…' : 'Load more (${_items.length}/$_total)'),
                    ),
                  ),
              ],
            ),
    );
  }
}
