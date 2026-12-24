import 'package:material_ui/material_ui.dart';

import 'models/app_settings.dart';
import 'services/native_bridge.dart';
import 'services/smart_router.dart';
import 'ui/home_screen.dart';
import 'ui/onboarding_screen.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const StudioNovaApp());
}

class StudioNovaApp extends StatefulWidget {
  const StudioNovaApp({super.key});

  @override
  State<StudioNovaApp> createState() => _StudioNovaAppState();
}

class _StudioNovaAppState extends State<StudioNovaApp> {
  final NativeBridge _bridge = NativeBridge();
  late final SmartRouter _smartRouter = SmartRouter(bridge: _bridge);

  AppSettings? _settings;
  bool _hasApiKey = false;

  @override
  void initState() {
    super.initState();
    _bootstrap();
  }

  Future<void> _bootstrap() async {
    final rawJson = await _bridge.loadSettingsJson();
    final key = await _bridge.loadApiKey();
    if (!mounted) return;
    setState(() {
      _settings = AppSettings.fromJsonString(rawJson);
      _hasApiKey = key != null && key.trim().isNotEmpty;
    });
  }

  @override
  Widget build(BuildContext context) {
    final loaded = _settings;
    return MaterialApp(
      title: 'Nova by Arpit JR',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorSchemeSeed: const Color(0xFF38BDF8),
        brightness: Brightness.dark,
        useMaterial3: true,
      ),
      home: loaded == null
          ? const Scaffold(body: Center(child: CircularProgressIndicator()))
          : (!loaded.onboardingCompleted || !_hasApiKey)
              ? OnboardingScreen(
                  bridge: _bridge,
                  smartRouter: _smartRouter,
                  initialSettings: loaded,
                  onCompleted: (updated) {
                    setState(() {
                      _settings = updated;
                      _hasApiKey = true;
                    });
                  },
                )
              : HomeScreen(
                  bridge: _bridge,
                  smartRouter: _smartRouter,
                  settings: loaded,
                  onSettingsChanged: (updated) => setState(() => _settings = updated),
                  onDataDeleted: () {
                    setState(() {
                      _settings = AppSettings();
                      _hasApiKey = false;
                    });
                  },
                ),
    );
  }
}
