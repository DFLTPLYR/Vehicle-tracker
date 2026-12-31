import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

import 'api_client.dart';
import 'format.dart';

/// Try to extract one JPEG frame from [buffer] (the backend emits
/// `--frame\r\nContent-Type: image/jpeg\r\nContent-Length: N\r\n\r\n<jpeg>\r\n`).
/// Returns the JPEG and how many buffer bytes it consumed, or null if the
/// buffer doesn't hold a complete frame yet.
({Uint8List jpeg, int consumed})? tryParseMjpegFrame(List<int> buffer) {
  final text = latin1.decode(buffer);
  final headerEnd = text.indexOf('\r\n\r\n');
  if (headerEnd < 0) return null;
  final header = text.substring(0, headerEnd);
  final match = RegExp(r'Content-Length:\s*(\d+)').firstMatch(header);
  if (match == null) return null;
  final len = int.parse(match.group(1)!);
  final start = headerEnd + 4;
  if (buffer.length < start + len) return null;
  final jpeg = Uint8List.fromList(buffer.sublist(start, start + len));
  var consumed = start + len;
  // Trailing CRLF after the JPEG payload.
  if (buffer.length >= consumed + 2 &&
      buffer[consumed] == 13 &&
      buffer[consumed + 1] == 10) {
    consumed += 2;
  }
  return (jpeg: jpeg, consumed: consumed);
}

/// Live MJPEG preview widget with automatic reconnect.
class MjpegView extends StatefulWidget {
  final ApiClient client;
  final String cameraId;
  const MjpegView({super.key, required this.client, required this.cameraId});

  @override
  State<MjpegView> createState() => _MjpegViewState();
}

class _MjpegViewState extends State<MjpegView> {
  Uint8List? _frame;
  String? _error;
  bool _showHint = false;
  bool _disposed = false;
  http.Client? _httpClient;
  Timer? _hintTimer;

  @override
  void initState() {
    super.initState();
    _hintTimer = Timer(const Duration(seconds: 8), () {
      if (mounted && _frame == null) setState(() => _showHint = true);
    });
    _connectLoop();
  }

  @override
  void dispose() {
    _disposed = true;
    _hintTimer?.cancel();
    _httpClient?.close();
    super.dispose();
  }

  Future<void> _connectLoop() async {
    while (!_disposed) {
      _httpClient = http.Client();
      try {
        final req = http.Request('GET', widget.client.config.previewUri(widget.cameraId));
        if (widget.client.config.token.isNotEmpty) {
          req.headers['Authorization'] = 'Bearer ${widget.client.config.token}';
        }
        final res = await _httpClient!
            .send(req)
            .timeout(const Duration(seconds: 10));
        if (res.statusCode != 200) {
          throw ApiException(res.statusCode, 'preview HTTP ${res.statusCode}');
        }
        if (!_disposed) setState(() => _error = null);
        final buffer = <int>[];
        await for (final chunk in res.stream) {
          if (_disposed) break;
          buffer.addAll(chunk);
          var parsed = tryParseMjpegFrame(buffer);
          while (parsed != null) {
            buffer.removeRange(0, parsed.consumed);
            if (!_disposed) {
              setState(() {
                _frame = parsed!.jpeg;
                _showHint = false;
              });
            }
            parsed = tryParseMjpegFrame(buffer);
          }
          // Guard against unbounded growth on malformed streams.
          if (buffer.length > 8 * 1024 * 1024) buffer.clear();
        }
      } catch (e) {
        if (!_disposed) {
          final msg = e is ApiException && e.statusCode == 404
              ? 'No picture yet. Check that the camera is started.'
              : friendlyError(e);
          setState(() => _error = msg);
        }
      } finally {
        _httpClient?.close();
        _httpClient = null;
      }
      if (!_disposed) await Future.delayed(const Duration(seconds: 2));
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_frame != null) {
      return Image.memory(_frame!, fit: BoxFit.contain, gaplessPlayback: true);
    }
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const CircularProgressIndicator(),
          const SizedBox(height: 12),
          Text(
            _error ??
                (_showHint
                    ? 'No picture yet. Check that the camera is started.'
                    : 'Connecting…'),
            textAlign: TextAlign.center,
          ),
        ],
      ),
    );
  }
}
