import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:vehicle_tracker_mobile/api_client.dart';

void main() {
  group('normalizeBaseUrl', () {
    test('adds scheme and strips trailing slashes', () {
      expect(normalizeBaseUrl(' 192.168.1.3:8080// '), 'http://192.168.1.3:8080');
      expect(normalizeBaseUrl('https://cam.example/'), 'https://cam.example');
      expect(normalizeBaseUrl('http://host:8080///'), 'http://host:8080');
    });

    test('rejects empty or non-http URLs', () {
      expect(() => normalizeBaseUrl('   '), throwsFormatException);
      expect(() => normalizeBaseUrl('ftp://host'), throwsFormatException);
      expect(() => normalizeBaseUrl('http://'), throwsFormatException);
    });
  });

  group('ServerConfig URIs', () {
    test('copyWith strips trailing slash and keeps or replaces token', () {
      const cfg = ServerConfig(baseUrl: 'http://old:8080', token: 'abc');
      final same = cfg.copyWith(baseUrl: 'https://new.example//');
      expect(same.baseUrl, 'https://new.example');
      expect(same.token, 'abc');
      expect(cfg.copyWith(token: 'xyz').token, 'xyz');
      expect(cfg.copyWith(token: '').token, '');
    });

    test('api, preview and websocket URIs include token only when set', () {
      const cfg = ServerConfig(baseUrl: 'https://cam.example', token: 'secret');
      expect(
        cfg.uri('/api/v1/health', {'limit': '5'}).toString(),
        'https://cam.example/api/v1/health?limit=5',
      );
      expect(cfg.uri('health').toString(), 'https://cam.example/health');
      expect(
        cfg.previewUri('cam-1').toString(),
        'https://cam.example/preview/cam-1?token=secret',
      );
      expect(
        cfg.wsUri('/ws/cameras/cam-1').toString(),
        'wss://cam.example/ws/cameras/cam-1?token=secret',
      );

      const open = ServerConfig(baseUrl: 'http://192.168.1.3:8080', token: '');
      expect(open.previewUri('cam-1').toString(), 'http://192.168.1.3:8080/preview/cam-1');
      expect(
        open.wsUri('ws/cameras/cam-1').toString(),
        'ws://192.168.1.3:8080/ws/cameras/cam-1',
      );
    });
  });

  test('ApiClient lines, focus, frame and error handling over HTTP', () async {
    final seen = <Map<String, dynamic>>[];
    dynamic focus = {'x1': 0.2, 'y1': 0, 'x2': 0.8, 'y2': 1};
    dynamic created;
    dynamic lines = [
      {'id': 7, 'camera_id': 'cam-1', 'name': 'main', 'x1': 0, 'y1': 0.5, 'x2': 1, 'y2': 0.5},
    ];

    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((req) async {
      final body = await utf8.decoder.bind(req).join();
      seen.add({
        'method': req.method,
        'path': req.uri.path,
        'auth': req.headers.value('authorization'),
        'body': body,
      });
      final res = req.response;
      if (req.headers.value('authorization') != 'Bearer tok') {
        res.statusCode = 401;
        res.write('denied');
      } else if (req.uri.path == '/api/v1/cameras/cam-1/focus' && req.method == 'GET') {
        res.headers.contentType = ContentType.json;
        res.write(jsonEncode(focus));
      } else if (req.uri.path == '/api/v1/cameras/cam-1/focus' && req.method == 'PUT') {
        focus = jsonDecode(body);
        res.headers.contentType = ContentType.json;
        res.write(jsonEncode(focus));
      } else if (req.uri.path == '/api/v1/rtsp/devices' && req.method == 'GET') {
        res.headers.contentType = ContentType.json;
        res.write(jsonEncode({
          'devices': [
            {
              'name': 'phone/stream',
              'url': 'rtsp://127.0.0.1:8554/phone/stream',
            },
          ],
        }));
      } else if (req.uri.path == '/api/v1/cameras' && req.method == 'POST') {
        created = jsonDecode(body);
        res.headers.contentType = ContentType.json;
        res.write(jsonEncode(created));
      } else if (req.uri.path == '/api/v1/cameras/cam-9' && req.method == 'DELETE') {
        res.headers.contentType = ContentType.json;
        res.write(jsonEncode({'id': 'cam-9', 'deleted': true}));
      } else if (req.uri.path == '/api/v1/cameras/cam-1/lines' && req.method == 'GET') {
        res.headers.contentType = ContentType.json;
        res.write(jsonEncode(lines));
      } else if (req.uri.path == '/api/v1/cameras/cam-1/lines' && req.method == 'PUT') {
        lines = jsonDecode(body);
        res.headers.contentType = ContentType.json;
        res.write(jsonEncode(lines));
      } else if (req.uri.path == '/api/v1/cameras/cam-1/frame.jpg') {
        res.headers.contentType = ContentType('image', 'jpeg');
        res.add([0xFF, 0xD8, 0xFF, 0xD9]);
      } else {
        res.statusCode = 404;
        res.write('missing');
      }
      await res.close();
    });

    final client = ApiClient(
      ServerConfig(baseUrl: 'http://127.0.0.1:${server.port}', token: 'tok'),
    );
    try {
      expect(await client.focus('cam-1'), {'x1': 0.2, 'y1': 0.0, 'x2': 0.8, 'y2': 1.0});

      const newFocus = {'x1': 0.1, 'y1': 0.2, 'x2': 0.9, 'y2': 0.8};
      await client.setFocus('cam-1', newFocus);
      expect(await client.focus('cam-1'), newFocus);

      await client.setFocus('cam-1', null);
      expect(await client.focus('cam-1'), isNull);

      final readLines = await client.lines('cam-1');
      expect(readLines.single['name'], 'main');
      final saved = await client.setLines('cam-1', [
        {'name': 'gate', 'x1': 0.0, 'y1': 0.4, 'x2': 1.0, 'y2': 0.4},
      ]);
      expect(saved.single['name'], 'gate');
      expect((await client.lines('cam-1')).single['name'], 'gate');

      expect(await client.frameBytes('cam-1'), [0xFF, 0xD8, 0xFF, 0xD9]);

      final added = await client.addCamera({
        'id': 'cam-9',
        'name': 'Gate',
        'source_type': 'rtsp',
        'url': 'rtsp://192.168.1.50:8554/phone/stream',
        'enabled': true,
      });
      expect(added['id'], 'cam-9');
      expect(created['name'], 'Gate');
      expect(seen.any((r) => r['method'] == 'POST' && r['path'] == '/api/v1/cameras'), isTrue);

      final deleted = await client.deleteCamera('cam-9');
      expect(deleted['deleted'], isTrue);

      final devices = await client.rtspDevices();
      expect(devices.single['name'], 'phone/stream');
      expect(devices.single['url'], 'rtsp://127.0.0.1:8554/phone/stream');

      await expectLater(
        client.snapshotBytes('/api/v1/cameras/cam-1/snapshots/missing.jpg'),
        throwsA(isA<ApiException>().having((e) => e.statusCode, 'statusCode', 404)),
      );

      expect(seen.every((r) => r['auth'] == 'Bearer tok'), isTrue);
      final putBodies = seen
          .where((r) => r['method'] == 'PUT' && (r['path'] as String).endsWith('/focus'))
          .map((r) => r['body'])
          .toList();
      expect(putBodies, [
        jsonEncode(newFocus),
        'null',
      ]);
    } finally {
      client.close();
      await server.close(force: true);
    }
  });
}
