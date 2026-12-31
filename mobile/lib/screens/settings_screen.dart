import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../api_client.dart';
import '../format.dart';
import 'lines_screen.dart';

/// Edit server URL + token. Returns the saved [ServerConfig] via pop.
class SettingsScreen extends StatefulWidget {
  final ServerConfig initial;
  final bool firstRun;
  final ValueChanged<ServerConfig>? onSaved;
  final bool largeText;
  final ValueChanged<bool>? onLargeTextChanged;

  const SettingsScreen({
    super.key,
    required this.initial,
    this.firstRun = false,
    this.onSaved,
    this.largeText = false,
    this.onLargeTextChanged,
  });

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  late final TextEditingController _url;
  late final TextEditingController _token;
  late bool _largeText;
  bool _showToken = false;
  bool _busy = false;
  String? _result;

  @override
  void initState() {
    super.initState();
    _url = TextEditingController(text: widget.initial.baseUrl);
    _token = TextEditingController(text: widget.initial.token);
    _largeText = widget.largeText;
  }

  @override
  void dispose() {
    _url.dispose();
    _token.dispose();
    super.dispose();
  }

  ServerConfig _fromFields() => widget.initial.copyWith(
        baseUrl: normalizeBaseUrl(_url.text),
        token: _token.text.trim(),
      );

  // shortcut: manual address entry / paste only; add QR scanning
  // (mobile_scanner) after a real-phone field test needs it.
  Future<void> _paste() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text?.trim() ?? '';
    if (text.isEmpty) {
      setState(() => _result = 'Nothing copied yet. Copy the server details first.');
      return;
    }
    final parts = text
        .split(RegExp(r'[\s|,;]+'))
        .where((p) => p.isNotEmpty)
        .toList();
    if (parts.isEmpty) return;
    final url = parts.first;
    if (!url.contains('.') && !url.contains('://')) {
      setState(() => _result = 'That does not look like a server address.');
      return;
    }
    setState(() {
      _url.text = url;
      if (parts.length > 1) _token.text = parts[1];
      _result = parts.length > 1
          ? 'Address and password pasted. Tap Connect.'
          : 'Address pasted. Enter the password if needed.';
    });
  }

  Future<void> _test() async {
    setState(() {
      _busy = true;
      _result = null;
    });
    final ServerConfig cfg;
    try {
      cfg = _fromFields();
    } catch (e) {
      setState(() {
        _result = e is FormatException ? e.message : friendlyError(e);
        _busy = false;
      });
      return;
    }
    final client = ApiClient(cfg);
    try {
      await client.health();
      if (mounted) {
        setState(() => _result = 'Connected. The details are correct.');
      }
    } catch (e) {
      if (mounted) setState(() => _result = friendlyError(e));
    } finally {
      client.close();
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _save() async {
    final ServerConfig cfg;
    try {
      cfg = _fromFields();
    } catch (e) {
      setState(() => _result = e is FormatException ? e.message : friendlyError(e));
      return;
    }
    await saveConfig(cfg);
    if (!mounted) return;
    if (widget.onSaved != null) {
      widget.onSaved!(cfg);
    } else {
      Navigator.pop(context, cfg);
    }
  }

  void _setLargeText(bool value) {
    setState(() => _largeText = value);
    widget.onLargeTextChanged?.call(value);
  }

  Future<void> _openLines() async {
    final ServerConfig cfg;
    try {
      cfg = _fromFields();
    } catch (e) {
      setState(() => _result = e is FormatException ? e.message : friendlyError(e));
      return;
    }
    final client = ApiClient(cfg);
    try {
      await Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => CameraLinesListScreen(client: client),
        ),
      );
    } finally {
      client.close();
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.firstRun ? 'Connect to server' : 'Settings'),
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          if (widget.firstRun) ...[
            const Text(
              'Ask the installer for the server address and password, or copy the setup details you were sent and tap "Paste copied details".',
            ),
            const SizedBox(height: 16),
          ],
          TextField(
            controller: _url,
            decoration: const InputDecoration(
              labelText: 'Server address',
              hintText: 'http://192.168.x.x:8080',
              helperText: 'For example http://192.168.1.3:8080',
              helperMaxLines: 3,
              border: OutlineInputBorder(),
            ),
            keyboardType: TextInputType.url,
            autocorrect: false,
            style: const TextStyle(fontSize: 20),
          ),
          const SizedBox(height: 16),
          TextField(
            controller: _token,
            decoration: InputDecoration(
              labelText: 'Password',
              helperText: 'Leave empty if the server has no password',
              helperMaxLines: 3,
              border: const OutlineInputBorder(),
              suffixIcon: IconButton(
                tooltip: _showToken ? 'Hide password' : 'Show password',
                icon: Icon(_showToken ? Icons.visibility_off : Icons.visibility),
                onPressed: () => setState(() => _showToken = !_showToken),
              ),
            ),
            autocorrect: false,
            obscureText: !_showToken,
            style: const TextStyle(fontSize: 20),
          ),
          const SizedBox(height: 16),
          OutlinedButton.icon(
            onPressed: _paste,
            icon: const Icon(Icons.content_paste),
            label: const Text('Paste copied details'),
          ),
          const SizedBox(height: 16),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Larger text'),
            subtitle: const Text('Makes everything easier to read'),
            value: _largeText,
            onChanged: _setLargeText,
          ),
          const Divider(height: 32),
          Text('Camera lines', style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 4),
          const Text('Drag the counting lines on the camera picture.'),
          const SizedBox(height: 8),
          OutlinedButton.icon(
            onPressed: _openLines,
            icon: const Icon(Icons.tune),
            label: const Text('Edit camera lines'),
          ),
          const SizedBox(height: 16),
          Row(
            children: [
              Expanded(
                child: OutlinedButton(
                  onPressed: _busy ? null : _test,
                  child: _busy
                      ? const SizedBox(
                          width: 20, height: 20,
                          child: CircularProgressIndicator(strokeWidth: 2))
                      : const Text('Test'),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: FilledButton(
                  onPressed: _save,
                  child: Text(widget.firstRun ? 'Connect' : 'Save'),
                ),
              ),
            ],
          ),
          if (_result != null) ...[
            const SizedBox(height: 20),
            Text(
              _result!,
              style: Theme.of(context).textTheme.titleMedium,
            ),
          ],
        ],
      ),
    );
  }
}
