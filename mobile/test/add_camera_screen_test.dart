import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vehicle_tracker_mobile/api_client.dart';
import 'package:vehicle_tracker_mobile/screens/add_camera_screen.dart';

class _FakeApiClient extends ApiClient {
  final List<Map<String, dynamic>> devices;
  Map<String, dynamic>? added;

  _FakeApiClient({this.devices = const []})
      : super(const ServerConfig(baseUrl: 'http://test', token: ''));

  @override
  Future<List<Map<String, dynamic>>> rtspDevices() async => devices;

  @override
  Future<dynamic> addCamera(Map<String, dynamic> camera) async {
    added = camera;
    return camera;
  }
}

void main() {
  testWidgets('add camera form requires name and address', (tester) async {
    final client = _FakeApiClient();
    await tester.pumpWidget(MaterialApp(home: AddCameraScreen(client: client)));
    await tester.pump();

    await tester.tap(find.text('Save camera'));
    await tester.pump();
    expect(find.text('Give the camera a name.'), findsOneWidget);

    await tester.enterText(find.byType(TextField).at(0), 'Gate');
    await tester.tap(find.text('Save camera'));
    await tester.pump();
    expect(find.text('Enter the camera address.'), findsOneWidget);

    client.close();
  });

  testWidgets('add camera lists MediaMTX streams and fills the form', (tester) async {
    final client = _FakeApiClient(devices: [
      {
        'name': 'phone/stream',
        'url': 'rtsp://192.168.1.50:8554/phone/stream',
      },
    ]);
    await tester.pumpWidget(MaterialApp(home: AddCameraScreen(client: client)));
    await tester.pump();
    expect(find.text('phone/stream'), findsOneWidget);

    await tester.tap(find.text('phone/stream'));
    await tester.pump();
    final fields = tester.widgetList<TextField>(find.byType(TextField)).toList();
    expect(fields[0].controller?.text, 'phone/stream');
    expect(fields[1].controller?.text, 'rtsp://192.168.1.50:8554/phone/stream');

    client.close();
  });
}
