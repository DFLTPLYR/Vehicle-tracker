import 'package:flutter/material.dart';

import '../api_client.dart';

/// Edit server URL + token. Returns the saved [ServerConfig] via pop.
class SettingsScreen extends StatefulWidget {
  final ServerConfig initial;
  final bool firstRun;
  final ValueChanged<ServerConfig>? onSaved;
  const SettingsScreen({
    super.key,
    required this.initial,
    this.firstRun = false,
    this.onSaved,
  });

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  late final TextEditingController _url;
  late final TextEditingController _token;
  bool _busy = false;
  String? _result;

  @override
  void initState() {
    super.initState();
    _url = TextEditingController(text: widget.initial.baseUrl);
    _token = TextEditingController(text: widget.initial.token);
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
        _result = 'Failed: ${e is FormatException ? e.message : e}';
        _busy = false;
      });
      return;
    }
    final client = ApiClient(cfg);
    try {
      final h = await client.health();
      setState(() => _result = 'Connected: ${h['status']}');
    } catch (e) {
      setState(() => _result = 'Failed: $e');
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
      setState(() => _result = '${e is FormatException ? e.message : e}');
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

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.firstRun ? 'Connect to server' : 'Server settings'),
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          TextField(
            controller: _url,
            decoration: const InputDecoration(
              labelText: 'Backend URL',
              hintText: 'http://192.168.x.x:8080 or cameraurl.tld',
              helperText: 'URL or IP:port of the car-counter server',
              border: OutlineInputBorder(),
            ),
            keyboardType: TextInputType.url,
            autocorrect: false,
          ),
          const SizedBox(height: 16),
          TextField(
            controller: _token,
            decoration: const InputDecoration(
              labelText: 'API token',
              helperText: 'server.api_token from config/default.toml (blank if unset)',
              border: OutlineInputBorder(),
            ),
            autocorrect: false,
            obscureText: true,
          ),
          const SizedBox(height: 20),
          Row(
            children: [
              Expanded(
                child: OutlinedButton(
                  onPressed: _busy ? null : _test,
                  child: _busy
                      ? const SizedBox(
                          width: 16, height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2))
                      : const Text('Test connection'),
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
            const SizedBox(height: 16),
            Text(_result!),
          ],
        ],
      ),
    );
  }
}
