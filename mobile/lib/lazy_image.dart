import 'dart:typed_data';

import 'package:flutter/material.dart';

/// Loads a snapshot only when it is built (i.e. scrolled into the viewport).
class LazySnapshotImage extends StatefulWidget {
  final String url;
  final Future<Uint8List> Function(String url) loader;
  final BoxFit fit;

  const LazySnapshotImage({
    super.key,
    required this.url,
    required this.loader,
    this.fit = BoxFit.cover,
  });

  @override
  State<LazySnapshotImage> createState() => _LazySnapshotImageState();
}

class _LazySnapshotImageState extends State<LazySnapshotImage> {
  late Future<Uint8List> _future;

  @override
  void initState() {
    super.initState();
    _future = widget.loader(widget.url);
  }

  @override
  void didUpdateWidget(covariant LazySnapshotImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.url != widget.url) {
      _future = widget.loader(widget.url);
    }
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<Uint8List>(
      future: _future,
      builder: (context, snap) {
        if (snap.hasData) {
          return Image.memory(snap.data!, fit: widget.fit, gaplessPlayback: true);
        }
        if (snap.hasError) {
          return const Center(child: Icon(Icons.broken_image_outlined));
        }
        return Container(
          color: Colors.black12,
          child: const Center(child: CircularProgressIndicator()),
        );
      },
    );
  }
}
