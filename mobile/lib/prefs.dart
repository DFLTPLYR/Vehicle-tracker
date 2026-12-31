import 'package:flutter_secure_storage/flutter_secure_storage.dart';

const _largeTextKey = 'large_text';

Future<bool> loadLargeText() async {
  const storage = FlutterSecureStorage();
  return (await storage.read(key: _largeTextKey)) == 'true';
}

Future<void> saveLargeText(bool value) async {
  const storage = FlutterSecureStorage();
  await storage.write(key: _largeTextKey, value: value ? 'true' : 'false');
}
