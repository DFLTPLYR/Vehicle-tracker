import 'dart:typed_data';

import 'package:flutter/material.dart';

import 'format.dart';

/// Full-screen zoomable snapshot viewer with a clear back button.
class SnapshotViewer extends StatelessWidget {
  final Future<Uint8List> image;
  final String title;
  final String subtitle;

  const SnapshotViewer({
    super.key,
    required this.image,
    required this.title,
    required this.subtitle,
  });

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              title,
              style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w600),
            ),
            if (subtitle.isNotEmpty)
              Text(
                subtitle,
                style: const TextStyle(fontSize: 14, color: Colors.white70),
                overflow: TextOverflow.ellipsis,
              ),
          ],
        ),
      ),
      body: FutureBuilder<Uint8List>(
        future: image,
        builder: (context, snap) {
          if (snap.hasData) {
            return InteractiveViewer(
              minScale: 1,
              maxScale: 5,
              child: Center(child: Image.memory(snap.data!, fit: BoxFit.contain)),
            );
          }
          if (snap.hasError) {
            return Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Text(
                  'Could not load the picture.\n${friendlyError(snap.error!)}',
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: Colors.white, fontSize: 18),
                ),
              ),
            );
          }
          return const Center(child: CircularProgressIndicator());
        },
      ),
    );
  }
}
