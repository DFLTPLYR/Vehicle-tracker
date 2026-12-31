import 'package:flutter/material.dart';

import 'api_client.dart';
import 'screens/cameras_screen.dart';
import 'screens/dashboard_screen.dart';
import 'screens/gallery_screen.dart';
import 'screens/settings_screen.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const VehicleTrackerApp());
}

class VehicleTrackerApp extends StatefulWidget {
  const VehicleTrackerApp({super.key});

  @override
  State<VehicleTrackerApp> createState() => _VehicleTrackerAppState();
}

class _VehicleTrackerAppState extends State<VehicleTrackerApp> {
  final GlobalKey<NavigatorState> _navigatorKey = GlobalKey<NavigatorState>();
  ServerConfig? _config;
  ApiClient? _client;
  int _camerasEpoch = 0;
  int _tab = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final cfg = await loadConfig();
    if (!mounted) return;
    setState(() {
      _config = cfg;
      _client = ApiClient(cfg);
    });
  }

  Future<void> _openSettings() async {
    final cfg = _config;
    if (cfg == null) return;
    // This State's context is above MaterialApp, so it has no Navigator;
    // push through the navigator key instead.
    final result = await _navigatorKey.currentState?.push<ServerConfig>(
      MaterialPageRoute(builder: (_) => SettingsScreen(initial: cfg)),
    );
    if (result == null || !mounted) return;
    _client?.close();
    setState(() {
      _config = result;
      _client = ApiClient(result);
      _camerasEpoch++;
      _tab = 0;
    });
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      navigatorKey: _navigatorKey,
      title: 'Vehicle Tracker',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(
          seedColor: Colors.teal,
          brightness: Brightness.dark,
        ),
        useMaterial3: true,
      ),
      home: _config != null && _config!.baseUrl.isEmpty
          ? SettingsScreen(
              initial: _config!,
              firstRun: true,
              onSaved: (cfg) {
                setState(() {
                  _config = cfg;
                  _client = ApiClient(cfg);
                  _camerasEpoch++;
                  _tab = 0;
                });
              },
            )
          : Scaffold(
        appBar: AppBar(
          title: Text(const ['Cameras', 'Dashboard', 'Gallery'][_tab]),
          actions: [
            IconButton(
              icon: const Icon(Icons.settings),
              tooltip: 'Server settings',
              onPressed: _config == null ? null : _openSettings,
            ),
          ],
        ),
        body: _client == null
            ? const Center(child: CircularProgressIndicator())
            : switch (_tab) {
                0 => CamerasScreen(key: ValueKey(_camerasEpoch), client: _client!),
                1 => DashboardScreen(client: _client!),
                _ => GalleryScreen(client: _client!),
              },
        bottomNavigationBar: _client == null
            ? null
            : NavigationBar(
                selectedIndex: _tab,
                onDestinationSelected: (i) => setState(() => _tab = i),
                destinations: const [
                  NavigationDestination(icon: Icon(Icons.videocam), label: 'Cameras'),
                  NavigationDestination(icon: Icon(Icons.insights), label: 'Dashboard'),
                  NavigationDestination(icon: Icon(Icons.photo_library), label: 'Gallery'),
                ],
              ),
      ),
    );
  }
}
