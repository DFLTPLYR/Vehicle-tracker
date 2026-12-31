import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'api_client.dart';
import 'format.dart';
import 'prefs.dart';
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
  final GlobalKey<ScaffoldMessengerState> _messengerKey =
      GlobalKey<ScaffoldMessengerState>();
  ServerConfig? _config;
  ApiClient? _client;
  int _camerasEpoch = 0;
  int _tab = 0;
  bool _largeText = false;

  Timer? _alertTimer;
  Set<int>? _seenEventIds;
  final Map<String, String> _cameraNames = {};
  bool _polling = false;

  @override
  void initState() {
    super.initState();
    _load();
    loadLargeText().then((v) {
      if (mounted) setState(() => _largeText = v);
    });
  }

  @override
  void dispose() {
    _alertTimer?.cancel();
    _client?.close();
    super.dispose();
  }

  Future<void> _load() async {
    ServerConfig cfg;
    try {
      cfg = await loadConfig().timeout(const Duration(seconds: 5));
    } catch (_) {
      // A secure-storage failure must not leave the app stuck on the spinner.
      cfg = const ServerConfig(baseUrl: '', token: '');
    }
    if (!mounted) return;
    setState(() {
      _config = cfg;
      _client = ApiClient(cfg);
      _seenEventIds = null;
      _cameraNames.clear();
    });
    _startAlerts();
  }

  void _setLargeText(bool value) {
    setState(() => _largeText = value);
    saveLargeText(value);
  }

  void _startAlerts() {
    _alertTimer?.cancel();
    _seenEventIds = null;
    _cameraNames.clear();
    _alertTimer = Timer.periodic(const Duration(seconds: 5), (_) => _pollEvents());
    _pollEvents();
  }

  Future<void> _pollEvents() async {
    final client = _client;
    if (client == null || _polling) return;
    _polling = true;
    try {
      if (_cameraNames.isEmpty) {
        try {
          final cams = await client.cameras();
          for (final c in cams) {
            final m = (c as Map).cast<String, dynamic>();
            final id = m['id'].toString();
            _cameraNames[id] = m['name']?.toString() ?? id;
          }
        } catch (_) {
          // Retry on the next poll.
        }
      }
      final events = await client.recentEvents();
      final parsed =
          events.map((e) => (e as Map).cast<String, dynamic>()).toList();
      final ids = parsed
          .map((e) => (e['id'] as num?)?.toInt())
          .whereType<int>()
          .toSet();
      if (_seenEventIds == null) {
        _seenEventIds = ids;
        return;
      }
      final fresh = parsed
          .where((e) => !_seenEventIds!.contains((e['id'] as num?)?.toInt()))
          .toList();
      _seenEventIds!.addAll(ids);
      if (fresh.isNotEmpty && mounted) _announce(fresh);
    } catch (_) {
      // Ignore poll failures here; screens show their own connection state.
    } finally {
      _polling = false;
    }
  }

  void _announce(List<Map<String, dynamic>> events) {
    final e = events.first;
    final dir = friendlyDirection(e['direction']?.toString());
    final what = friendlyClass(e['class']?.toString());
    final verb = dir == 'IN'
        ? 'went in'
        : dir == 'OUT'
            ? 'went out'
            : 'passed';
    final camId = e['camera_id']?.toString() ?? '';
    final cam = _cameraNames[camId] ?? '';
    final more = events.length > 1 ? ' (+${events.length - 1} more)' : '';
    final message = '$what $verb${cam.isEmpty ? '' : ' · $cam'}$more';
    _messengerKey.currentState?..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        content: Text(
          message,
          style: const TextStyle(fontSize: 22, fontWeight: FontWeight.bold),
        ),
        backgroundColor:
            dir == 'IN' ? Colors.green.shade800 : Colors.orange.shade900,
        duration: const Duration(seconds: 6),
        behavior: SnackBarBehavior.floating,
      ));
    SystemSound.play(SystemSoundType.alert);
    HapticFeedback.heavyImpact();
  }

  Future<void> _openSettings() async {
    final cfg = _config;
    if (cfg == null) return;
    // This State's context is above MaterialApp, so it has no Navigator;
    // push through the navigator key instead.
    final result = await _navigatorKey.currentState?.push<ServerConfig>(
      MaterialPageRoute(
        builder: (_) => SettingsScreen(
          initial: cfg,
          largeText: _largeText,
          onLargeTextChanged: _setLargeText,
        ),
      ),
    );
    if (result == null || !mounted) return;
    _client?.close();
    setState(() {
      _config = result;
      _client = ApiClient(result);
      _camerasEpoch++;
      _tab = 0;
    });
    _startAlerts();
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      navigatorKey: _navigatorKey,
      scaffoldMessengerKey: _messengerKey,
      title: 'Vehicle Tracker',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF00695C),
          brightness: Brightness.light,
        ),
        useMaterial3: true,
        visualDensity: VisualDensity.comfortable,
        appBarTheme: const AppBarTheme(
          backgroundColor: Color(0xFF00695C),
          foregroundColor: Colors.white,
          titleTextStyle: TextStyle(
            fontSize: 24,
            fontWeight: FontWeight.w700,
            color: Colors.white,
          ),
        ),
        filledButtonTheme: FilledButtonThemeData(
          style: FilledButton.styleFrom(
            minimumSize: const Size(64, 56),
            textStyle: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
          ),
        ),
        outlinedButtonTheme: OutlinedButtonThemeData(
          style: OutlinedButton.styleFrom(
            minimumSize: const Size(64, 56),
            textStyle: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
          ),
        ),
        navigationBarTheme: const NavigationBarThemeData(
          height: 84,
          labelBehavior: NavigationDestinationLabelBehavior.alwaysShow,
        ),
        listTileTheme: const ListTileThemeData(
          minVerticalPadding: 10,
          titleTextStyle: TextStyle(
            fontSize: 20,
            fontWeight: FontWeight.w600,
            color: Colors.black87,
          ),
          subtitleTextStyle: TextStyle(fontSize: 16, color: Colors.black87),
        ),
      ),
      builder: (context, child) {
        final system = MediaQuery.textScalerOf(context).scale(1.0);
        final factor = _largeText ? 1.35 : 1.12;
        final scale = (system * factor).clamp(1.0, 2.0);
        return MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(scale)),
          child: child ?? const SizedBox.shrink(),
        );
      },
      home: _config != null && _config!.baseUrl.isEmpty
          ? SettingsScreen(
              initial: _config!,
              firstRun: true,
              largeText: _largeText,
              onLargeTextChanged: _setLargeText,
              onSaved: (cfg) {
                setState(() {
                  _config = cfg;
                  _client = ApiClient(cfg);
                  _camerasEpoch++;
                  _tab = 0;
                  _seenEventIds = null;
                  _cameraNames.clear();
                });
                _startAlerts();
              },
            )
          : Scaffold(
              appBar: AppBar(
                title: Text(const ['Home', 'Cameras', 'Gallery'][_tab]),
                actions: [
                  TextButton.icon(
                    onPressed: _config == null ? null : _openSettings,
                    style: TextButton.styleFrom(
                      foregroundColor: Colors.white,
                      textStyle:
                          const TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
                    ),
                    icon: const Icon(Icons.settings),
                    label: const Text('Settings'),
                  ),
                ],
              ),
              body: _client == null
                  ? const Center(child: CircularProgressIndicator())
                  : switch (_tab) {
                      0 => DashboardScreen(client: _client!),
                      1 => CamerasScreen(key: ValueKey(_camerasEpoch), client: _client!),
                      _ => GalleryScreen(client: _client!),
                    },
              bottomNavigationBar: _client == null
                  ? null
                  : NavigationBar(
                      selectedIndex: _tab,
                      onDestinationSelected: (i) => setState(() => _tab = i),
                      destinations: const [
                        NavigationDestination(icon: Icon(Icons.home), label: 'Home'),
                        NavigationDestination(icon: Icon(Icons.videocam), label: 'Cameras'),
                        NavigationDestination(
                            icon: Icon(Icons.photo_library), label: 'Gallery'),
                      ],
                    ),
            ),
    );
  }
}
