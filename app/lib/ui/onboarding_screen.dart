import 'package:material_ui/material_ui.dart';

import '../models/app_settings.dart';
import '../services/native_bridge.dart';
import '../services/safety_guard.dart';
import '../services/smart_router.dart';
import 'privacy_policy_screen.dart';

class OnboardingScreen extends StatefulWidget {
  const OnboardingScreen({
    super.key,
    required this.bridge,
    required this.smartRouter,
    required this.initialSettings,
    required this.onCompleted,
  });

  final NativeBridge bridge;
  final SmartRouter smartRouter;
  final AppSettings initialSettings;
  final ValueChanged<AppSettings> onCompleted;

  @override
  State<OnboardingScreen> createState() => _OnboardingScreenState();
}

class _OnboardingScreenState extends State<OnboardingScreen> {
  int _step = 0;
  bool _age18 = false;
  bool _outsideRestrictedRegion = false;
  bool _privacyAccepted = false;
  bool _micGranted = false;
  bool _overlayGranted = false;
  bool _batteryGranted = false;
  bool _testingKey = false;
  String? _keyStatus;
  bool _keySuccess = false;

  final _keyController = TextEditingController();

  @override
  void initState() {
    super.initState();
    _age18 = widget.initialSettings.age18Confirmed;
    _outsideRestrictedRegion = widget.initialSettings.regionConfirmed;
    _privacyAccepted = widget.initialSettings.privacyAccepted;
    _checkExistingPermission();
  }

  Future<void> _checkExistingPermission() async {
    try {
      final granted = await widget.bridge.hasMicPermission();
      final overlay = await widget.bridge.canDrawOverlays();
      final battery = await widget.bridge.isIgnoringBatteryOptimizations();
      if (mounted) {
        setState(() {
          _micGranted = granted;
          _overlayGranted = overlay;
          _batteryGranted = battery;
        });
      }
    } catch (_) {}
  }

  @override
  void dispose() {
    _keyController.dispose();
    super.dispose();
  }

  Future<void> _requestMic() async {
    final granted = await widget.bridge.requestPermissions();
    if (!mounted) return;
    setState(() => _micGranted = granted);
    if (!granted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: const Text(
            'Choose "While using the app" for Microphone — or tap App Settings / Skip for now.',
          ),
          action: SnackBarAction(
            label: 'App Settings',
            onPressed: () => widget.bridge.openAppSettings(),
          ),
        ),
      );
    }
  }

  Future<void> _requestOverlay() async {
    await widget.bridge.requestOverlayPermission();
    await Future<void>.delayed(const Duration(milliseconds: 500));
    await _checkExistingPermission();
  }

  Future<void> _requestBattery() async {
    await widget.bridge.requestIgnoreBatteryOptimizations();
    await Future<void>.delayed(const Duration(milliseconds: 500));
    await _checkExistingPermission();
  }

  Future<void> _verifyAndSaveKey() async {
    final key = _keyController.text.trim();
    final formatErr = SafetyGuard.validateApiKeyFormat(key);
    if (formatErr != null) {
      setState(() {
        _keyStatus = formatErr;
        _keySuccess = false;
      });
      return;
    }

    setState(() {
      _testingKey = true;
      _keyStatus = 'Testing connection with Gemini 3.8 Flash (free tier)...';
      _keySuccess = false;
    });

    final res = await widget.smartRouter.testApiKey(key);
    if (!mounted) return;

    if (res.ok) {
      await widget.bridge.saveApiKey(key);
      setState(() {
        _testingKey = false;
        _keySuccess = true;
        _keyStatus = 'Key verified and saved securely in Android Keystore.';
      });
    } else {
      setState(() {
        _testingKey = false;
        _keySuccess = false;
        _keyStatus = res.text;
      });
    }
  }

  Future<void> _finishOnboarding() async {
    final updated = widget.initialSettings.copyWith(
      age18Confirmed: _age18,
      regionConfirmed: _outsideRestrictedRegion,
      privacyAccepted: _privacyAccepted,
      onboardingCompleted: true,
      preferredLiveModel: widget.smartRouter.selectedLiveModel,
      preferredHelperModel: widget.smartRouter.selectedHelperModel,
    );
    await widget.bridge.saveSettingsJson(updated.toJsonString());
    widget.onCompleted(updated);
  }

  @override
  Widget build(BuildContext context) {
    final steps = [
      _buildAgeAndRegionStep(),
      _buildPrivacyStep(),
      _buildPermissionsStep(),
      _buildApiKeyStep(),
    ];

    return Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text.rich(
              TextSpan(
                children: [
                  const TextSpan(
                    text: 'NOVA',
                    style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold, letterSpacing: 1.0),
                  ),
                  TextSpan(
                    text: ' by Arpit  (${_step + 1}/4)',
                    style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w500),
                  ),
                ],
              ),
            ),
            Text(
              "the director's space",
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
        ),
      ),
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: steps[_step],
        ),
      ),
    );
  }

  Widget _buildAgeAndRegionStep() {
    final canProceed = _age18 && _outsideRestrictedRegion;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          'Adults Only (18+) & Region Check',
          style: Theme.of(context).textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.bold),
        ),
        const SizedBox(height: 12),
        const Text(
          'Studio Nova is a standalone voice assistant powered by your own Google Gemini API key. To comply with Gemini API rules, please confirm both items below:',
        ),
        const SizedBox(height: 20),
        CheckboxListTile(
          value: _age18,
          onChanged: (v) => setState(() => _age18 = v ?? false),
          title: const Text('I confirm I am 18 years of age or older.'),
          controlAffinity: ListTileControlAffinity.leading,
        ),
        CheckboxListTile(
          value: _outsideRestrictedRegion,
          onChanged: (v) => setState(() => _outsideRestrictedRegion = v ?? false),
          title: const Text(
            'I confirm I am NOT located in the EEA (European Economic Area), Switzerland, or the United Kingdom.',
          ),
          controlAffinity: ListTileControlAffinity.leading,
        ),
        const Spacer(),
        FilledButton(
          onPressed: canProceed ? () => setState(() => _step = 1) : null,
          child: const Text('Continue'),
        ),
      ],
    );
  }

  Widget _buildPrivacyStep() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          'Plain-Words Privacy Notice',
          style: Theme.of(context).textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.bold),
        ),
        const SizedBox(height: 12),
        Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: Theme.of(context).colorScheme.errorContainer.withValues(alpha: 0.35),
            borderRadius: BorderRadius.circular(12),
          ),
          child: const Text(
            'Warning about Google Free Tier:\n'
            'If you use a free Gemini API key, Google may use your voice/text prompts and replies to improve its products, and human reviewers may inspect them.\n\n'
            'Do NOT share passwords, bank info, medical data, or confidential client projects.',
          ),
        ),
        const SizedBox(height: 14),
        const Text(
          '• Wake-word listening ("Nova") stays offline on your phone.\n'
          '• Your API key stays encrypted in Android Keystore.\n'
          '• You can wipe everything anytime via Delete My Data.',
        ),
        const SizedBox(height: 8),
        TextButton(
          onPressed: () {
            Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => const PrivacyPolicyScreen()),
            );
          },
          child: const Text('Read Full Plain-Words Privacy Policy'),
        ),
        const SizedBox(height: 8),
        CheckboxListTile(
          value: _privacyAccepted,
          onChanged: (v) => setState(() => _privacyAccepted = v ?? false),
          title: const Text('I understand and accept the privacy notice.'),
          controlAffinity: ListTileControlAffinity.leading,
        ),
        const Spacer(),
        Row(
          children: [
            OutlinedButton(
              onPressed: () => setState(() => _step = 0),
              child: const Text('Back'),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: FilledButton(
                onPressed: _privacyAccepted ? () => setState(() => _step = 2) : null,
                child: const Text('Continue'),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildPermissionsStep() {
    return SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'Set Up Voice & Siri-Style Control',
            style: Theme.of(context).textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 6),
          const Text(
            'You never need to delete or reinstall this app — you can change any permission later from Settings.',
            style: TextStyle(fontSize: 13, color: Color(0xFF9AA4B5)),
          ),
          const SizedBox(height: 14),
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: Icon(
              _micGranted ? Icons.check_circle : Icons.mic_none,
              color: _micGranted ? const Color(0xFF83D9BA) : null,
            ),
            title: const Text('1. Microphone Access (Required for Voice)'),
            subtitle: const Text(
              'Tap Grant below and choose "While using the app". Audio stays local until you say your wake name.',
            ),
            trailing: FilledButton.tonal(
              onPressed: _requestMic,
              child: Text(_micGranted ? 'Granted' : 'Allow'),
            ),
          ),
          if (!_micGranted)
            Align(
              alignment: Alignment.centerRight,
              child: TextButton.icon(
                onPressed: () async {
                  await widget.bridge.openAppSettings();
                  await Future<void>.delayed(const Duration(milliseconds: 500));
                  await _checkExistingPermission();
                },
                icon: const Icon(Icons.settings_outlined, size: 17),
                label: const Text('Open App Permissions'),
              ),
            ),
          const Divider(height: 20),
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: Icon(
              _overlayGranted ? Icons.check_circle : Icons.layers_outlined,
              color: _overlayGranted ? const Color(0xFF83D9BA) : const Color(0xFFE5B980),
            ),
            title: const Text('2. Siri Floating Glass + Seamless App Switching'),
            subtitle: const Text(
              'Allows NOVA to show a Siri-style floating pill and open WhatsApp → Instagram → Snapchat back-to-back.',
            ),
            trailing: OutlinedButton(
              onPressed: _requestOverlay,
              child: Text(_overlayGranted ? 'Enabled' : 'Enable'),
            ),
          ),
          const Divider(height: 20),
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: Icon(
              _batteryGranted ? Icons.check_circle : Icons.battery_saver_outlined,
              color: _batteryGranted ? const Color(0xFF83D9BA) : null,
            ),
            title: const Text('3. Stay Awake After Closing (Optional)'),
            subtitle: const Text(
              'Keeps wake listening running in background even when you are in other apps.',
            ),
            trailing: OutlinedButton(
              onPressed: _requestBattery,
              child: Text(_batteryGranted ? 'Allowed' : 'Allow'),
            ),
          ),
          const SizedBox(height: 22),
          Row(
            children: [
              OutlinedButton(
                onPressed: () => setState(() => _step = 1),
                child: const Text('Back'),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: FilledButton(
                  onPressed: () => setState(() => _step = 3),
                  child: Text(_micGranted ? 'Continue' : 'Continue Anyway (Enable Later)'),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildApiKeyStep() {
    return SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'Add Your Free Gemini API Key',
            style: Theme.of(context).textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 10),
          const Text(
            '1. Open aistudio.google.com/apikey in your browser and sign in.\n'
            '2. Tap "Create API key" (stay on the Free tier — do NOT enable billing).\n'
            '3. Copy the key and paste it below.',
          ),
          const SizedBox(height: 12),
          OutlinedButton.icon(
            onPressed: () => widget.bridge.openWebsite('https://aistudio.google.com/apikey'),
            icon: const Icon(Icons.open_in_new),
            label: const Text('Open Google AI Studio'),
          ),
          const SizedBox(height: 16),
          TextField(
            controller: _keyController,
            obscureText: true,
            autocorrect: false,
            enableSuggestions: false,
            decoration: const InputDecoration(
              labelText: 'Gemini API Key (AIza... or AQ....)',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 12),
          FilledButton.tonal(
            onPressed: _testingKey ? null : _verifyAndSaveKey,
            child: Text(_testingKey ? 'Checking...' : 'Verify & Save Key'),
          ),
          if (_keyStatus != null) ...[
            const SizedBox(height: 12),
            Text(
              _keyStatus!,
              style: TextStyle(
                color: _keySuccess ? Colors.greenAccent : Theme.of(context).colorScheme.error,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
          const SizedBox(height: 24),
          Row(
            children: [
              OutlinedButton(
                onPressed: () => setState(() => _step = 2),
                child: const Text('Back'),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: FilledButton(
                  onPressed: _keySuccess ? _finishOnboarding : null,
                  child: const Text('Start Using Nova'),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
