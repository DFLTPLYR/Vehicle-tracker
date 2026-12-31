import 'package:flutter/material.dart';

import '../api_client.dart';
import '../format.dart';

const _sourceTypes = {
  'rtsp': (
    'RTSP stream',
    'rtsp://192.168.1.50:8554/phone/stream',
  ),
  'rtsps': (
    'Secure RTSP stream',
    'rtsps://192.168.1.50:8554/phone/stream',
  ),
  'usb': (
    'USB camera',
    '/dev/video0 (Linux) or video=Integrated Camera (Windows)',
  ),
  'v4l2': (
    'Video capture device',
    '/dev/video0',
  ),
  'file': (
    'Video file on server',
    '/path/on/server/video.mp4',
  ),
};

/// Form to add a camera from the phone via POST /api/v1/cameras.
class AddCameraScreen extends StatefulWidget {
  final ApiClient client;
  const AddCameraScreen({super.key, required this.client});

  @override
  State<AddCameraScreen> createState() => _AddCameraScreenState();
}

class _AddCameraScreenState extends State<AddCameraScreen> {
  final _name = TextEditingController();
  final _url = TextEditingController();
  String _sourceType = 'rtsp';
  bool _saving = false;
  String? _error;
  List<Map<String, dynamic>> _devices = [];
  bool _devicesLoading = true;
  String? _devicesError;

  @override
  void initState() {
    super.initState();
    _fetchDevices();
  }

  @override
  void dispose() {
    _name.dispose();
    _url.dispose();
    super.dispose();
  }

  Future<void> _fetchDevices() async {
    try {
      final devices = await widget.client.rtspDevices();
      if (!mounted) return;
      setState(() {
        _devices = devices;
        _devicesLoading = false;
        _devicesError = null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _devicesLoading = false;
        _devicesError =
            e is ApiException && e.statusCode == 502
                ? 'MediaMTX is not reachable. Start MediaMTX, then tap refresh — or enter the address below.'
                : '${friendlyError(e)} You can enter the address below.';
      });
    }
  }

  void _refreshDevices() {
    setState(() {
      _devicesLoading = true;
      _devicesError = null;
    });
    _fetchDevices();
  }

  void _pickDevice(Map<String, dynamic> device) {
    final url = device['url']?.toString() ?? '';
    final name = device['name']?.toString() ?? '';
    setState(() {
      _url.text = url;
      _sourceType = url.startsWith('rtsps://') ? 'rtsps' : 'rtsp';
      if (_name.text.trim().isEmpty) _name.text = name;
      _error = null;
    });
  }

  Future<void> _save() async {
    final name = _name.text.trim();
    final url = _url.text.trim();
    if (name.isEmpty) {
      setState(() => _error = 'Give the camera a name.');
      return;
    }
    if (url.isEmpty) {
      setState(() => _error = 'Enter the camera address.');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await widget.client.addCamera({
        'id': 'cam-${DateTime.now().millisecondsSinceEpoch}',
        'name': name,
        'source_type': _sourceType,
        'url': url,
        'enabled': true,
      });
      if (!mounted) return;
      Navigator.pop(context, true);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = friendlyError(e);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final hint = _sourceTypes[_sourceType]!.$2;
    return Scaffold(
      appBar: AppBar(title: const Text('Add camera')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          const Text(
            'Enter the camera details from your stream or recorder.',
          ),
          const SizedBox(height: 16),
          TextField(
            controller: _name,
            decoration: const InputDecoration(
              labelText: 'Camera name',
              hintText: 'Gate camera',
              border: OutlineInputBorder(),
            ),
            style: const TextStyle(fontSize: 20),
          ),
          const SizedBox(height: 16),
          DropdownButtonFormField<String>(
            value: _sourceType,
            decoration: const InputDecoration(
              labelText: 'Camera type',
              border: OutlineInputBorder(),
            ),
            style: const TextStyle(fontSize: 20, color: Colors.black87),
            items: _sourceTypes.entries
                .map((e) => DropdownMenuItem(
                      value: e.key,
                      child: Text(e.value.$1),
                    ))
                .toList(),
            onChanged: (v) {
              if (v != null) setState(() => _sourceType = v);
            },
          ),
          const SizedBox(height: 16),
          if (_sourceType == 'rtsp' || _sourceType == 'rtsps') ...[
            Row(
              children: [
                Expanded(
                  child: Text(
                    'Available streams',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ),
                IconButton(
                  tooltip: 'Refresh streams',
                  onPressed: _devicesLoading ? null : _refreshDevices,
                  icon: const Icon(Icons.refresh),
                ),
              ],
            ),
            if (_devicesLoading)
              const LinearProgressIndicator()
            else if (_devicesError != null)
              Text(
                _devicesError!,
                style: Theme.of(context).textTheme.bodyMedium,
              )
            else if (_devices.isEmpty)
              const Text(
                'No streams are published on MediaMTX right now. Start your phone stream, then tap refresh or enter the address below.',
              )
            else
              ..._devices.map((d) {
                final name = d['name']?.toString() ?? '';
                final url = d['url']?.toString() ?? '';
                final selected = _url.text.trim() == url;
                return Card(
                  margin: const EdgeInsets.only(bottom: 8),
                  child: ListTile(
                    leading: Icon(
                      selected ? Icons.check_circle : Icons.videocam,
                      size: 30,
                      color: selected
                          ? Colors.green.shade700
                          : Theme.of(context).colorScheme.primary,
                    ),
                    title: Text(name),
                    subtitle: Text(url),
                    onTap: () => _pickDevice(d),
                  ),
                );
              }),
            const SizedBox(height: 12),
          ],
          TextField(
            controller: _url,
            decoration: InputDecoration(
              labelText: 'Camera address',
              hintText: hint,
              helperText: hint,
              helperMaxLines: 3,
              border: const OutlineInputBorder(),
            ),
            keyboardType: TextInputType.url,
            autocorrect: false,
            style: const TextStyle(fontSize: 20),
          ),
          const SizedBox(height: 20),
          FilledButton.icon(
            onPressed: _saving ? null : _save,
            icon: _saving
                ? const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.add),
            label: const Text('Save camera'),
          ),
          if (_error != null) ...[
            const SizedBox(height: 16),
            Text(
              _error!,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w600,
                color: Colors.red.shade800,
              ),
            ),
          ],
        ],
      ),
    );
  }
}
