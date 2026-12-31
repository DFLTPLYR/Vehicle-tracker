import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../api_client.dart';
import '../format.dart';
import '../line_math.dart';

const _lineColors = [
  Color(0xFFD81B60),
  Color(0xFF1E88E5),
  Color(0xFF43A047),
  Color(0xFFFB8C00),
  Color(0xFF8E24AA),
];

const _focusColor = Color(0xFF00ACC1);

double _num(dynamic v) =>
    v is num ? v.toDouble() : double.tryParse(v?.toString() ?? '') ?? 0;

/// List of cameras whose counting lines can be edited.
class CameraLinesListScreen extends StatefulWidget {
  final ApiClient client;
  const CameraLinesListScreen({super.key, required this.client});

  @override
  State<CameraLinesListScreen> createState() => _CameraLinesListScreenState();
}

class _CameraLinesListScreenState extends State<CameraLinesListScreen> {
  List<Map<String, dynamic>>? _cams;
  Object? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final cams = (await widget.client.cameras()).cast<Map<String, dynamic>>();
      if (!mounted) return;
      setState(() {
        _cams = cams;
        _error = null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = e);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Camera lines')),
      body: _error != null && _cams == null
          ? ListView(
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
                  onPressed: () {
                    setState(() => _error = null);
                    _load();
                  },
                  icon: const Icon(Icons.refresh),
                  label: const Text('Try again'),
                ),
              ],
            )
          : _cams == null
              ? const Center(child: CircularProgressIndicator())
              : _cams!.isEmpty
                  ? const Center(
                      child: Padding(
                        padding: EdgeInsets.all(24),
                        child: Text(
                          'No cameras set up yet.',
                          textAlign: TextAlign.center,
                        ),
                      ),
                    )
                  : ListView(
                      children: _cams!.map((c) {
                        final id = c['id'].toString();
                        final name = c['name']?.toString() ?? id;
                        final lines = ((c['lines'] as List?) ?? const []).length;
                        return ListTile(
                          leading: const Icon(Icons.tune, size: 32),
                          title: Text(name),
                          subtitle: Text(
                            lines == 1 ? '1 line' : '$lines lines',
                          ),
                          trailing: const Icon(Icons.chevron_right, size: 32),
                          onTap: () async {
                            await Navigator.push(
                              context,
                              MaterialPageRoute(
                                builder: (_) => LineEditorScreen(
                                  client: widget.client,
                                  cameraId: id,
                                  cameraName: name,
                                ),
                              ),
                            );
                            _load();
                          },
                        );
                      }).toList(),
                    ),
    );
  }
}

class _EditLine {
  final int key;
  String name;
  double x1;
  double y1;
  double x2;
  double y2;
  _EditLine({
    required this.key,
    required this.name,
    required this.x1,
    required this.y1,
    required this.x2,
    required this.y2,
  });
}

class _FocusBox {
  double x1;
  double y1;
  double x2;
  double y2;
  _FocusBox({
    required this.x1,
    required this.y1,
    required this.x2,
    required this.y2,
  });
}

enum _FocusHandle { topLeft, topRight, bottomLeft, bottomRight, move }

class _FocusTarget {
  final _FocusHandle handle;
  final double startX1;
  final double startY1;
  final double startX2;
  final double startY2;
  final Offset startLocal;
  const _FocusTarget({
    required this.handle,
    required this.startX1,
    required this.startY1,
    required this.startX2,
    required this.startY2,
    required this.startLocal,
  });
}

class _EditorImage {
  final Uint8List bytes;
  final int width;
  final int height;
  const _EditorImage(this.bytes, this.width, this.height);
}

enum _Handle { start, end, move }

class _DragTarget {
  final int index;
  final _Handle handle;
  final double startX1;
  final double startY1;
  final double startX2;
  final double startY2;
  final Offset startLocal;
  const _DragTarget({
    required this.index,
    required this.handle,
    required this.startX1,
    required this.startY1,
    required this.startX2,
    required this.startY2,
    required this.startLocal,
  });
}

/// Drag-and-drop counting-line editor over a clean camera frame.
class LineEditorScreen extends StatefulWidget {
  final ApiClient client;
  final String cameraId;
  final String cameraName;
  const LineEditorScreen({
    super.key,
    required this.client,
    required this.cameraId,
    required this.cameraName,
  });

  @override
  State<LineEditorScreen> createState() => _LineEditorScreenState();
}

class _LineEditorScreenState extends State<LineEditorScreen> {
  List<_EditLine> _lines = [];
  _FocusBox? _focus;
  _EditorImage? _image;
  Object? _error;
  bool _loading = true;
  bool _saving = false;
  int _nextKey = 1;
  _DragTarget? _drag;
  _FocusTarget? _focusDrag;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<_EditorImage> _fetchImage() async {
    final bytes = await widget.client.frameBytes(widget.cameraId);
    final codec = await ui.instantiateImageCodec(bytes);
    final frame = await codec.getNextFrame();
    final width = frame.image.width;
    final height = frame.image.height;
    frame.image.dispose();
    codec.dispose();
    return _EditorImage(bytes, width, height);
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final image = await _fetchImage();
      final rawLines = await widget.client.lines(widget.cameraId);
      final rawFocus = await widget.client.focus(widget.cameraId);
      if (!mounted) return;
      setState(() {
        _image = image;
        _focus = rawFocus == null
            ? null
            : _FocusBox(
                x1: clamp01(rawFocus['x1'] ?? 0),
                y1: clamp01(rawFocus['y1'] ?? 0),
                x2: clamp01(rawFocus['x2'] ?? 1),
                y2: clamp01(rawFocus['y2'] ?? 1),
              );
        _lines = rawLines
            .map((m) => _EditLine(
                  key: _nextKey++,
                  name: m['name']?.toString() ?? 'Line',
                  x1: clamp01(_num(m['x1'])),
                  y1: clamp01(_num(m['y1'])),
                  x2: clamp01(_num(m['x2'])),
                  y2: clamp01(_num(m['y2'])),
                ))
            .toList();
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e;
        _loading = false;
      });
    }
  }

  String _loadErrorText(Object error) {
    if (error is ApiException && error.statusCode == 404) {
      return 'No picture from the camera yet. Start the camera, then tap Try again.';
    }
    return friendlyError(error);
  }

  void _message(String text) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        content: Text(
          text,
          style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
        ),
      ));
  }

  void _addLine() {
    final n = _lines.length + 1;
    final y = clamp01(0.35 + 0.1 * ((n - 1) % 5));
    setState(() {
      _lines.add(_EditLine(
        key: _nextKey++,
        name: 'Line $n',
        x1: 0.1,
        y1: y,
        x2: 0.9,
        y2: y,
      ));
    });
  }

  void _deleteLine(int index) {
    setState(() {
      _lines.removeAt(index);
      _drag = null;
    });
  }

  void _addFocus() {
    setState(() {
      _focus = _FocusBox(x1: 0.15, y1: 0.15, x2: 0.85, y2: 0.85);
    });
  }

  void _removeFocus() {
    setState(() {
      _focus = null;
      _focusDrag = null;
    });
  }

  void _swapLine(int index) {
    final l = _lines[index];
    setState(() {
      final ox = l.x1;
      final oy = l.y1;
      l.x1 = l.x2;
      l.y1 = l.y2;
      l.x2 = ox;
      l.y2 = oy;
    });
  }

  Future<void> _save() async {
    for (final l in _lines) {
      if (l.name.trim().isEmpty) {
        _message('Give every line a name.');
        return;
      }
      if ((l.x1 - l.x2).abs() < 0.005 && (l.y1 - l.y2).abs() < 0.005) {
        _message('A line is too short. Drag its ends apart.');
        return;
      }
    }
    if (_lines.isEmpty) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Save with no lines?'),
          content: const Text('No cars will be counted without a line.'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Go back'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Save anyway'),
            ),
          ],
        ),
      );
      if (ok != true || !mounted) return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final payload = _lines
          .map((l) => <String, dynamic>{
                'name': l.name.trim(),
                'x1': l.x1,
                'y1': l.y1,
                'x2': l.x2,
                'y2': l.y2,
              })
          .toList();
      await widget.client.setLines(widget.cameraId, payload);
      final f = _focus;
      await widget.client.setFocus(
        widget.cameraId,
        f == null
            ? null
            : <String, double>{
                'x1': f.x1,
                'y1': f.y1,
                'x2': f.x2,
                'y2': f.y2,
              },
      );
      if (!mounted) return;
      setState(() => _saving = false);
      _message('Lines saved.');
    } catch (e) {
      if (!mounted) return;
      setState(() => _saving = false);
      _message(friendlyError(e));
    }
  }

  void _onPanStart(DragStartDetails d, Size size) {
    final pos = d.localPosition;
    const hit = 44.0;
    int? bestIndex;
    _Handle? bestHandle;
    var bestDist = double.infinity;
    for (var i = _lines.length - 1; i >= 0; i--) {
      final l = _lines[i];
      final start = Offset(l.x1 * size.width, l.y1 * size.height);
      final end = Offset(l.x2 * size.width, l.y2 * size.height);
      final mid = Offset((start.dx + end.dx) / 2, (start.dy + end.dy) / 2);
      void consider(Offset p, _Handle h) {
        final dist = (p - pos).distance;
        if (dist <= hit && dist < bestDist) {
          bestDist = dist;
          bestIndex = i;
          bestHandle = h;
        }
      }

      consider(start, _Handle.start);
      consider(end, _Handle.end);
      consider(mid, _Handle.move);
    }
    if (bestIndex != null && bestHandle != null) {
      final l = _lines[bestIndex!];
      setState(() {
        _focusDrag = null;
        _drag = _DragTarget(
          index: bestIndex!,
          handle: bestHandle!,
          startX1: l.x1,
          startY1: l.y1,
          startX2: l.x2,
          startY2: l.y2,
          startLocal: pos,
        );
      });
      return;
    }
    final f = _focus;
    if (f != null) {
      final tl = Offset(f.x1 * size.width, f.y1 * size.height);
      final tr = Offset(f.x2 * size.width, f.y1 * size.height);
      final bl = Offset(f.x1 * size.width, f.y2 * size.height);
      final br = Offset(f.x2 * size.width, f.y2 * size.height);
      final corners = <MapEntry<_FocusHandle, Offset>>[
        MapEntry(_FocusHandle.topLeft, tl),
        MapEntry(_FocusHandle.topRight, tr),
        MapEntry(_FocusHandle.bottomLeft, bl),
        MapEntry(_FocusHandle.bottomRight, br),
      ];
      _FocusHandle? corner;
      var best = double.infinity;
      for (final c in corners) {
        final dist = (c.value - pos).distance;
        if (dist <= hit && dist < best) {
          best = dist;
          corner = c.key;
        }
      }
      final inside = pos.dx >= tl.dx &&
          pos.dx <= tr.dx &&
          pos.dy >= tl.dy &&
          pos.dy <= bl.dy;
      if (corner != null || inside) {
        setState(() {
          _drag = null;
          _focusDrag = _FocusTarget(
            handle: corner ?? _FocusHandle.move,
            startX1: f.x1,
            startY1: f.y1,
            startX2: f.x2,
            startY2: f.y2,
            startLocal: pos,
          );
        });
        return;
      }
    }
    setState(() {
      _drag = null;
      _focusDrag = null;
    });
  }

  void _onPanUpdate(DragUpdateDetails d, Size size) {
    final pos = d.localPosition;
    final drag = _drag;
    if (drag != null) {
      final l = _lines[drag.index];
      setState(() {
        switch (drag.handle) {
          case _Handle.start:
            l.x1 = clamp01(pos.dx / size.width);
            l.y1 = clamp01(pos.dy / size.height);
            break;
          case _Handle.end:
            l.x2 = clamp01(pos.dx / size.width);
            l.y2 = clamp01(pos.dy / size.height);
            break;
          case _Handle.move:
            final dx = (pos.dx - drag.startLocal.dx) / size.width;
            final dy = (pos.dy - drag.startLocal.dy) / size.height;
            final moved = moveLine(
              x1: drag.startX1,
              y1: drag.startY1,
              x2: drag.startX2,
              y2: drag.startY2,
              dx: dx,
              dy: dy,
            );
            l.x1 = moved.x1;
            l.y1 = moved.y1;
            l.x2 = moved.x2;
            l.y2 = moved.y2;
            break;
        }
      });
      return;
    }
    final fd = _focusDrag;
    final f = _focus;
    if (fd != null && f != null) {
      final nx = clamp01(pos.dx / size.width);
      final ny = clamp01(pos.dy / size.height);
      setState(() {
        switch (fd.handle) {
          case _FocusHandle.topLeft:
            f.x1 = clampRange(nx, 0, f.x2 - 0.02);
            f.y1 = clampRange(ny, 0, f.y2 - 0.02);
            break;
          case _FocusHandle.topRight:
            f.x2 = clampRange(nx, f.x1 + 0.02, 1);
            f.y1 = clampRange(ny, 0, f.y2 - 0.02);
            break;
          case _FocusHandle.bottomLeft:
            f.x1 = clampRange(nx, 0, f.x2 - 0.02);
            f.y2 = clampRange(ny, f.y1 + 0.02, 1);
            break;
          case _FocusHandle.bottomRight:
            f.x2 = clampRange(nx, f.x1 + 0.02, 1);
            f.y2 = clampRange(ny, f.y1 + 0.02, 1);
            break;
          case _FocusHandle.move:
            final dx = (pos.dx - fd.startLocal.dx) / size.width;
            final dy = (pos.dy - fd.startLocal.dy) / size.height;
            final moved = moveLine(
              x1: fd.startX1,
              y1: fd.startY1,
              x2: fd.startX2,
              y2: fd.startY2,
              dx: dx,
              dy: dy,
            );
            f.x1 = moved.x1;
            f.y1 = moved.y1;
            f.x2 = moved.x2;
            f.y2 = moved.y2;
            break;
        }
      });
    }
  }

  Widget _buildCanvas(_EditorImage image) {
    return LayoutBuilder(builder: (context, constraints) {
      final maxW = constraints.maxWidth;
      final maxH = constraints.maxHeight;
      final imgAspect = image.width / image.height;
      final boxAspect = maxW / maxH;
      final double w;
      final double h;
      if (imgAspect > boxAspect) {
        w = maxW;
        h = w / imgAspect;
      } else {
        h = maxH;
        w = h * imgAspect;
      }
      final size = Size(w, h);
      return Center(
        child: SizedBox(
          width: w,
          height: h,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onPanStart: (d) => _onPanStart(d, size),
            onPanUpdate: (d) => _onPanUpdate(d, size),
            onPanEnd: (_) => setState(() {
              _drag = null;
              _focusDrag = null;
            }),
            onPanCancel: () => setState(() {
              _drag = null;
              _focusDrag = null;
            }),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(12),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  Image.memory(image.bytes, fit: BoxFit.fill, gaplessPlayback: true),
                  CustomPaint(
                    painter: _LinesPainter(
                      lines: _lines,
                      colors: _lineColors,
                      focus: _focus,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    });
  }

  Widget _buildLineList() {
    if (_lines.isEmpty) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(16),
          child: Text(
            'No lines yet. Tap "Add line" to add one.',
            textAlign: TextAlign.center,
          ),
        ),
      );
    }
    return ListView.builder(
      padding: const EdgeInsets.symmetric(horizontal: 12),
      itemCount: _lines.length,
      itemBuilder: (context, i) {
        final l = _lines[i];
        final color = _lineColors[i % _lineColors.length];
        return Card(
          key: ValueKey(l.key),
          margin: const EdgeInsets.only(bottom: 8),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 2, 2, 2),
            child: Row(
              children: [
                Container(
                  width: 14,
                  height: 14,
                  decoration: BoxDecoration(color: color, shape: BoxShape.circle),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: TextFormField(
                    initialValue: l.name,
                    decoration: const InputDecoration(
                      labelText: 'Line name',
                      isDense: true,
                      border: UnderlineInputBorder(),
                    ),
                    onChanged: (v) => l.name = v,
                  ),
                ),
                IconButton(
                  tooltip: 'Swap IN and OUT',
                  icon: const Icon(Icons.swap_horiz),
                  onPressed: () => _swapLine(i),
                ),
                IconButton(
                  tooltip: 'Delete line',
                  icon: const Icon(Icons.delete_outline),
                  onPressed: () => _deleteLine(i),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Counting lines')),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null || _image == null
              ? ListView(
                  padding: const EdgeInsets.all(24),
                  children: [
                    const SizedBox(height: 24),
                    Icon(Icons.cloud_off, size: 64, color: Colors.grey.shade600),
                    const SizedBox(height: 12),
                    Text(
                      _loadErrorText(_error ?? Exception('no image')),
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
              : SafeArea(
                  child: Column(
                    children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(12, 10, 12, 4),
                        child: Text(
                          '${widget.cameraName}\nDrag line circles to place each line; the arrow is the IN side, ⇄ swaps IN/OUT. Drag the box to limit where cars are counted; cars outside are ignored.',
                          style: Theme.of(context).textTheme.bodyMedium,
                        ),
                      ),
                      Expanded(
                        flex: 3,
                        child: Padding(
                          padding: const EdgeInsets.all(8),
                          child: _buildCanvas(_image!),
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                        child: Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          alignment: WrapAlignment.center,
                          children: [
                            OutlinedButton.icon(
                              onPressed: _addLine,
                              icon: const Icon(Icons.add),
                              label: const Text('Add line'),
                            ),
                            OutlinedButton.icon(
                              onPressed: _focus == null ? _addFocus : _removeFocus,
                              icon: Icon(_focus == null
                                  ? Icons.crop_free
                                  : Icons.crop_free_outlined),
                              label: Text(
                                _focus == null ? 'Add focus box' : 'Remove focus box',
                              ),
                            ),
                            FilledButton.icon(
                              onPressed: _saving ? null : _save,
                              icon: _saving
                                  ? const SizedBox(
                                      width: 18,
                                      height: 18,
                                      child: CircularProgressIndicator(strokeWidth: 2),
                                    )
                                  : const Icon(Icons.save),
                              label: const Text('Save'),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 8),
                      Expanded(flex: 2, child: _buildLineList()),
                    ],
                  ),
                ),
    );
  }
}

class _LinesPainter extends CustomPainter {
  final List<_EditLine> lines;
  final List<Color> colors;
  final _FocusBox? focus;
  const _LinesPainter({required this.lines, required this.colors, this.focus});

  @override
  void paint(Canvas canvas, Size size) {
    final f = focus;
    if (f != null) {
      final rect = Rect.fromLTRB(
        f.x1 * size.width,
        f.y1 * size.height,
        f.x2 * size.width,
        f.y2 * size.height,
      );
      final outside = Path()
        ..addRect(Rect.fromLTWH(0, 0, size.width, size.height))
        ..addRect(rect)
        ..fillType = PathFillType.evenOdd;
      canvas.drawPath(outside, Paint()..color = Colors.black45);
      canvas.drawRect(
        rect,
        Paint()
          ..color = Colors.white
          ..style = PaintingStyle.stroke
          ..strokeWidth = 6,
      );
      canvas.drawRect(
        rect,
        Paint()
          ..color = _focusColor
          ..style = PaintingStyle.stroke
          ..strokeWidth = 3,
      );
      final border = Paint()
        ..color = _focusColor
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3;
      for (final p in [
        rect.topLeft,
        rect.topRight,
        rect.bottomLeft,
        rect.bottomRight,
      ]) {
        canvas.drawCircle(p, 14, Paint()..color = Colors.white);
        canvas.drawCircle(p, 14, border);
      }
      final center = rect.center;
      canvas.drawCircle(center, 16, Paint()..color = _focusColor);
      canvas.drawCircle(
        center,
        16,
        Paint()
          ..color = Colors.white
          ..style = PaintingStyle.stroke
          ..strokeWidth = 3,
      );
      final plus = Paint()
        ..color = Colors.white
        ..strokeWidth = 2.5
        ..strokeCap = StrokeCap.round;
      canvas.drawLine(center - const Offset(6, 0), center + const Offset(6, 0), plus);
      canvas.drawLine(center - const Offset(0, 6), center + const Offset(0, 6), plus);
    }
    for (var i = 0; i < lines.length; i++) {
      final l = lines[i];
      final color = colors[i % colors.length];
      final a = Offset(l.x1 * size.width, l.y1 * size.height);
      final b = Offset(l.x2 * size.width, l.y2 * size.height);
      final stroke = Paint()
        ..color = color
        ..strokeWidth = 5
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round;
      canvas.drawLine(a, b, stroke);

      final dir = b - a;
      final len = dir.distance;
      final mid = Offset((a.dx + b.dx) / 2, (a.dy + b.dy) / 2);
      if (len > 1) {
        final u = dir / len;
        final n = Offset(-u.dy, u.dx);
        final base = mid + n * 10;
        final tip = mid + n * 34;
        final perp = u * 8;
        final arrow = Path()
          ..moveTo(tip.dx, tip.dy)
          ..lineTo(base.dx + perp.dx, base.dy + perp.dy)
          ..lineTo(base.dx - perp.dx, base.dy - perp.dy)
          ..close();
        canvas.drawPath(arrow, Paint()..color = color);
      }

      final handleBorder = Paint()
        ..color = color
        ..strokeWidth = 3
        ..style = PaintingStyle.stroke;
      for (final p in [a, b]) {
        canvas.drawCircle(p, 15, Paint()..color = Colors.white);
        canvas.drawCircle(p, 15, handleBorder);
      }
      canvas.drawCircle(mid, 11, Paint()..color = Colors.white);
      canvas.drawCircle(mid, 11, handleBorder);
      canvas.drawCircle(mid, 4, Paint()..color = color);
    }
  }

  @override
  bool shouldRepaint(covariant _LinesPainter oldDelegate) => true;
}
