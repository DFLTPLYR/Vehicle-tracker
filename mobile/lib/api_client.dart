import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;

/// Server connection settings, persisted in platform secure storage.
class ServerConfig {
  final String baseUrl; // e.g. http://192.168.1.3:8080 (no trailing slash)
  final String token;

  const ServerConfig({required this.baseUrl, required this.token});

  ServerConfig copyWith({String? baseUrl, String? token}) => ServerConfig(
        baseUrl: (baseUrl ?? this.baseUrl).replaceAll(RegExp(r'/+$'), ''),
        token: token ?? this.token,
      );

  Uri uri(String path, [Map<String, String>? query]) {
    final p = path.startsWith('/') ? path : '/$path';
    return Uri.parse('$baseUrl$p').replace(
      queryParameters: query,
    );
  }

  Uri wsUri(String path) {
    final wsBase = baseUrl.replaceFirst('https://', 'wss://').replaceFirst('http://', 'ws://');
    final p = path.startsWith('/') ? path : '/$path';
    final u = Uri.parse('$wsBase$p');
    if (token.isEmpty) return u;
    return u.replace(queryParameters: {'token': token});
  }

  Uri previewUri(String cameraId) {
    final u = uri('/preview/$cameraId');
    if (token.isEmpty) return u;
    return u.replace(queryParameters: {'token': token});
  }
}

const _tokenKey = 'api_token';
const _urlKey = 'base_url';

/// Accepts `http://192.168.1.3:8080`, `cameraurl.tld`, etc. and returns a
/// scheme-normalized URL with no trailing slash.
String normalizeBaseUrl(String input) {
  var s = input.trim();
  if (s.isEmpty) throw const FormatException('Enter a server URL');
  if (!s.contains('://')) s = 'http://$s';
  final uri = Uri.tryParse(s);
  if (uri == null ||
      !(uri.scheme == 'http' || uri.scheme == 'https') ||
      uri.host.isEmpty) {
    throw const FormatException(
        'Enter a valid http(s) URL, e.g. http://192.168.x.x:8080 or cameraurl.tld');
  }
  return s.replaceAll(RegExp(r'/+$'), '');
}

Future<ServerConfig> loadConfig() async {
  const storage = FlutterSecureStorage();
  final token = await storage.read(key: _tokenKey) ?? '';
  final url = await storage.read(key: _urlKey) ?? '';
  return ServerConfig(baseUrl: url, token: token);
}

Future<void> saveConfig(ServerConfig cfg) async {
  const storage = FlutterSecureStorage();
  await storage.write(key: _urlKey, value: cfg.baseUrl);
  if (cfg.token.isEmpty) {
    await storage.delete(key: _tokenKey);
  } else {
    await storage.write(key: _tokenKey, value: cfg.token);
  }
}

class ApiException implements Exception {
  final int statusCode;
  final String body;
  ApiException(this.statusCode, this.body);
  @override
  String toString() => 'ApiException($statusCode): $body';
}

/// Thin REST client for the backend's /api/v1 routes.
const _networkTimeout = Duration(seconds: 10);

class ApiClient {
  final ServerConfig config;
  final http.Client _client = http.Client();

  ApiClient(this.config);

  Map<String, String> get _headers => {
        if (config.token.isNotEmpty) 'Authorization': 'Bearer ${config.token}',
      };

  Future<dynamic> _expectJson(http.Response res) async {
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw ApiException(res.statusCode, res.body);
    }
    return jsonDecode(res.body);
  }

  Future<dynamic> getJson(String path, [Map<String, String>? query]) async {
    final res =
        await _client.get(config.uri(path, query), headers: _headers).timeout(_networkTimeout);
    return _expectJson(res);
  }

  Future<dynamic> deleteJson(String path) async {
    final res =
        await _client.delete(config.uri(path), headers: _headers).timeout(_networkTimeout);
    return _expectJson(res);
  }

  Future<dynamic> postJson(String path, [Object? body]) async {
    final res = await _client
        .post(
          config.uri(path),
          headers: {..._headers, 'Content-Type': 'application/json'},
          body: body == null ? null : jsonEncode(body),
        )
        .timeout(_networkTimeout);
    return _expectJson(res);
  }

  Future<dynamic> putJson(String path, Object? body) async {
    final res = await _client
        .put(
          config.uri(path),
          headers: {..._headers, 'Content-Type': 'application/json'},
          body: jsonEncode(body),
        )
        .timeout(_networkTimeout);
    return _expectJson(res);
  }

  Future<dynamic> health() => getJson('/api/v1/health');

  Future<dynamic> addCamera(Map<String, dynamic> camera) =>
      postJson('/api/v1/cameras', camera);

  Future<dynamic> deleteCamera(String cameraId) =>
      deleteJson('/api/v1/cameras/$cameraId');

  /// Published MediaMTX streams available for adding a camera.
  Future<List<Map<String, dynamic>>> rtspDevices() async {
    final v = await getJson('/api/v1/rtsp/devices');
    final list = ((v as Map)['devices'] as List?) ?? const [];
    return list.map((e) => (e as Map).cast<String, dynamic>()).toList();
  }

  Future<List<dynamic>> cameras() async {
    final v = await getJson('/api/v1/cameras');
    return (v as List).cast<dynamic>();
  }

  Future<dynamic> detections(String cameraId) =>
      getJson('/api/v1/cameras/$cameraId/detections');

  Future<dynamic> counts(String cameraId, String period, {String? from}) =>
      getJson('/api/v1/cameras/$cameraId/counts', {
        'period': period,
        if (from != null) 'from': from,
      });

  Future<List<dynamic>> events(String cameraId, {int limit = 25}) async {
    final v = await getJson('/api/v1/events', {
      'camera_id': cameraId,
      'limit': '$limit',
    });
    return ((v as Map)['events'] as List).cast<dynamic>();
  }

  Future<List<dynamic>> recentEvents({int limit = 20}) async {
    final v = await getJson('/api/v1/events', {'limit': '$limit'});
    return ((v as Map)['events'] as List).cast<dynamic>();
  }

  Future<Map<String, dynamic>> snapshots(String cameraId,
      {int limit = 60, int offset = 0}) async {
    final v = await getJson('/api/v1/cameras/$cameraId/snapshots', {
      'limit': '$limit',
      'offset': '$offset',
    });
    return (v as Map).cast<String, dynamic>();
  }

  /// Download a snapshot image. [path] is the `url` field from a snapshot
  /// item (e.g. /api/v1/cameras/x/snapshots/name.jpg) or a bare filename
  /// path built by the caller.
  Future<Uint8List> snapshotBytes(String path) async {
    final res =
        await _client.get(config.uri(path), headers: _headers).timeout(_networkTimeout);
    if (res.statusCode != 200) throw ApiException(res.statusCode, res.body);
    return res.bodyBytes;
  }

  /// Clean (unannotated) current frame, used as the line-editor background.
  Future<Uint8List> frameBytes(String cameraId) =>
      snapshotBytes('/api/v1/cameras/$cameraId/frame.jpg');

  Future<List<Map<String, dynamic>>> lines(String cameraId) async {
    final v = await getJson('/api/v1/cameras/$cameraId/lines');
    return (v as List).map((e) => (e as Map).cast<String, dynamic>()).toList();
  }

  Future<List<Map<String, dynamic>>> setLines(
      String cameraId, List<Map<String, dynamic>> lines) async {
    final v = await putJson('/api/v1/cameras/$cameraId/lines', lines);
    return (v as List).map((e) => (e as Map).cast<String, dynamic>()).toList();
  }

  /// Detection focus area, or null when the whole frame is counted.
  Future<Map<String, double>?> focus(String cameraId) async {
    final v = await getJson('/api/v1/cameras/$cameraId/focus');
    if (v == null) return null;
    final m = (v as Map).cast<String, dynamic>();
    double n(String k) => ((m[k] as num?) ?? 0).toDouble();
    return {'x1': n('x1'), 'y1': n('y1'), 'x2': n('x2'), 'y2': n('y2')};
  }

  Future<void> setFocus(String cameraId, Map<String, double>? focus) async {
    await putJson('/api/v1/cameras/$cameraId/focus', focus);
  }

  Future<bool> showLines() async {
    final v = await getJson('/api/v1/settings');
    return (v as Map)['show_lines'] == true;
  }

  Future<bool> setShowLines(bool show) async {
    final v = await putJson('/api/v1/settings', {'show_lines': show});
    return (v as Map)['show_lines'] == true;
  }

  Future<dynamic> startCamera(String cameraId) =>
      postJson('/api/v1/cameras/$cameraId/start');

  Future<dynamic> stopCamera(String cameraId) =>
      postJson('/api/v1/cameras/$cameraId/stop');

  void close() => _client.close();
}
