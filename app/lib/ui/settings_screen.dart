import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import '../models/app_settings.dart';
import '../services/native_bridge.dart';
import '../services/safety_guard.dart';
import '../services/smart_router.dart';
import 'privacy_policy_screen.dart';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({
    super.key,
    required this.bridge,
    required this.smartRouter,
    required this.settings,
    required this.onSettingsChanged,
    required this.onDataDeleted,
  });

  final NativeBridge bridge;
  final SmartRouter smartRouter;
  final AppSettings settings;
  final ValueChanged<AppSettings> onSettingsChanged;
  final VoidCallback onDataDeleted;

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  late TextEditingController _nameController;
  final _newKeyController = TextEditingController();
  late TextEditingController _ideUrlController;
  late AppSettings _current;
  bool _overlayAllowed = false;
  Map<String, bool> _optionalPerms = const {};
  String _appVersion = '1.2.0';
  bool _checkingUpdate = false;
  bool _testingBridge = false;
  String? _bridgeStatus;
  UpdateCheckResult? _updateResult;

  @override
  void initState() {
    super.initState();
    _current = widget.settings;
    _nameController = TextEditingController(text: _current.assistantName);
    _ideUrlController = TextEditingController(text: _current.ideBridgeUrl);
    _refreshSystemStatus();
  }

  Future<void> _refreshSystemStatus() async {
    final overlay = await widget.bridge.canDrawOverlays();
    final version = await widget.bridge.getAppVersion();
    final opt = await widget.bridge.hasOptionalPermissions();
    if (!mounted) return;
    setState(() {
      _overlayAllowed = overlay;
      _appVersion = version;
      _optionalPerms = opt;
    });
  }

  Future<void> _testAndSaveIdeBridge() async {
    final url = _ideUrlController.text.trim();
    await _save(_current.copyWith(ideBridgeUrl: url));
    if (url.isEmpty) {
      if (mounted) setState(() => _bridgeStatus = 'Cleared IDE Bridge URL.');
      return;
    }
    setState(() {
      _testingBridge = true;
      _bridgeStatus = 'Testing local Wi-Fi connection...';
    });
    final res = await widget.bridge.testIdeBridge(url);
    if (!mounted) return;
    setState(() {
      _testingBridge = false;
      _bridgeStatus = (res['message'] as String?) ?? 'Connection checked.';
    });
  }

  Future<void> _checkForUpdates() async {
    if (_checkingUpdate) return;
    setState(() => _checkingUpdate = true);
    final result = await widget.smartRouter.checkForUpdate(_appVersion);
    if (!mounted) return;
    setState(() {
      _checkingUpdate = false;
      _updateResult = result;
    });
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(result.message)),
    );
  }

  @override
  void dispose() {
    _nameController.dispose();
    _newKeyController.dispose();
    _ideUrlController.dispose();
    super.dispose();
  }

  Future<void> _save(AppSettings next) async {
    setState(() => _current = next);
    await widget.bridge.saveSettingsJson(next.toJsonString());
    await widget.bridge.setWakeThreshold(next.wakeThreshold);
    await widget.bridge.setWakeWordEnabled(next.isWakeWordActive);
    widget.onSettingsChanged(next);
  }

  Future<void> _updateApiKey() async {
    final key = _newKeyController.text.trim();
    final err = SafetyGuard.validateApiKeyFormat(key);
    if (err != null) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(err)));
      return;
    }
    final res = await widget.smartRouter.testApiKey(key);
    if (!mounted) return;
    if (res.ok) {
      await widget.bridge.saveApiKey(key);
      _newKeyController.clear();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Updated Gemini API key securely.')),
      );
    } else {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(res.text)));
    }
  }

  Future<void> _showReportProblemDialog() async {
    final avg = _current.averageFirstAudioMs.toStringAsFixed(0);
    final rawReport = '''
Studio Nova Diagnostic Report
- Assistant Name: ${_current.assistantName}
- Local Nova Wake Word Active: ${_current.isNovaWakeModelActive}
- Average First Audio Latency: $avg ms (${_current.latencyHistory.length} turns)
- Search Grounding Available: ${widget.smartRouter.searchGroundingAvailable}
- Notes: Describe what happened here...
''';
    final safeReport = SafetyGuard.redactSecrets(rawReport);

    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Report a Problem'),
        content: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text('This summary excludes your API key. Copy it and share on GitHub Issues:'),
              const SizedBox(height: 12),
              SelectableText(safeReport, style: const TextStyle(fontSize: 12)),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('Close'),
          ),
          FilledButton(
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: safeReport));
              if (ctx.mounted) Navigator.of(ctx).pop();
              if (mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('Diagnostic summary copied (API key redacted).')),
                );
              }
            },
            child: const Text('Copy Report'),
          ),
        ],
      ),
    );
  }

  Future<void> _confirmDeleteAllData() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete My Data?'),
        content: const Text(
          'This immediately deletes your Gemini API key from Android Keystore, plus all local notes, logs, and settings.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Theme.of(ctx).colorScheme.error),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Delete Everything'),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      await widget.bridge.deleteAllData();
      if (mounted) {
        Navigator.of(context).pop();
        widget.onDataDeleted();
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final avgMs = _current.averageFirstAudioMs;
    return Scaffold(
      appBar: AppBar(title: const Text('Settings')),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          Text('Assistant Name & Wake Word', style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _nameController,
                  decoration: const InputDecoration(
                    labelText: 'Assistant Name (default: Nova)',
                    border: OutlineInputBorder(),
                  ),
                ),
              ),
              const SizedBox(width: 10),
              FilledButton(
                onPressed: () {
                  final name = _nameController.text.trim();
                  if (name.isNotEmpty) {
                    _save(_current.copyWith(assistantName: name));
                  }
                },
                child: const Text('Save'),
              ),
            ],
          ),
          const SizedBox(height: 8),
          SwitchListTile(
            value: _current.wakeWordEnabled,
            onChanged: (v) => _save(_current.copyWith(wakeWordEnabled: v)),
            title: Text('Hands-free "${_current.assistantName}" Wake Word'),
            subtitle: Text(
              _current.assistantName.trim().toLowerCase().contains('nova')
                  ? 'Running locally via openWakeWord ONNX (zero audio sent online before wake word).'
                  : 'Listening on-device for "${_current.assistantName}" (works offline anywhere on your phone).',
            ),
          ),
          ListTile(
            title: Text('Wake Sensitivity Threshold (${_current.wakeThreshold.toStringAsFixed(2)})'),
            subtitle: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Slider(
                  value: _current.wakeThreshold.clamp(0.25, 0.90),
                  min: 0.25,
                  max: 0.90,
                  divisions: 13,
                  onChanged: (v) => _save(_current.copyWith(wakeThreshold: v)),
                ),
                const Text('Lower = easier to wake at softer volume; Higher = fewer false triggers.'),
              ],
            ),
          ),
          ListTile(
            leading: const Icon(Icons.assistant_outlined),
            title: const Text('Set as Default Digital Assistant'),
            subtitle: const Text('Trigger NOVA via Power-button hold or corner swipe like Siri.'),
            trailing: OutlinedButton(
              onPressed: () => widget.bridge.requestAssistantRole(),
              child: const Text('Set Default'),
            ),
          ),
          ListTile(
            leading: Icon(
              _overlayAllowed ? Icons.layers_outlined : Icons.layers_clear_outlined,
              color: _overlayAllowed ? const Color(0xFF9CD4B8) : const Color(0xFFE8B478),
            ),
            title: const Text('Seamless App Switching (Display Over Apps)'),
            subtitle: Text(
              _overlayAllowed
                  ? 'Enabled — NOVA can switch across WhatsApp, Instagram, Snapchat, and more without pause.'
                  : 'Required on Android 10+ so 2nd/3rd background app-open commands open immediately.',
            ),
            trailing: OutlinedButton(
              onPressed: () async {
                await widget.bridge.requestOverlayPermission();
                await Future<void>.delayed(const Duration(milliseconds: 500));
                await _refreshSystemStatus();
              },
              child: Text(_overlayAllowed ? 'Active' : 'Enable'),
            ),
          ),
          ListTile(
            leading: const Icon(Icons.battery_saver_outlined),
            title: const Text('Keep Listening After Closing App'),
            subtitle: const Text('Allow background battery usage so NOVA stays awake when closed.'),
            trailing: OutlinedButton(
              onPressed: () => widget.bridge.requestIgnoreBatteryOptimizations(),
              child: const Text('Allow'),
            ),
          ),
          const Divider(height: 32),
          Text('Antigravity Workflows & System Tools', style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 8),
          SegmentedButton<String>(
            segments: const [
              ButtonSegment(value: 'agent', label: Text('Agent'), icon: Icon(Icons.account_tree_outlined, size: 16)),
              ButtonSegment(value: 'fast', label: Text('Fast Chat'), icon: Icon(Icons.bolt_outlined, size: 16)),
              ButtonSegment(value: 'text', label: Text('Text & PDF'), icon: Icon(Icons.picture_as_pdf_outlined, size: 16)),
            ],
            selected: {_current.assistantMode},
            onSelectionChanged: (s) => _save(_current.copyWith(assistantMode: s.first)),
          ),
          const SizedBox(height: 10),
          ListTile(
            leading: Icon(
              (_optionalPerms['contacts'] == true && _optionalPerms['callPhone'] == true)
                  ? Icons.contacts_outlined
                  : Icons.perm_phone_msg_outlined,
              color: (_optionalPerms['contacts'] == true) ? const Color(0xFF9CD4B8) : null,
            ),
            title: const Text('Contacts, Voice Calls & SMS Drafting'),
            subtitle: const Text(
              'Optional: lets NOVA find people by name, place confirmed calls, and prepare WhatsApp/SMS messages.',
            ),
            trailing: OutlinedButton(
              onPressed: () async {
                await widget.bridge.requestOptionalPermissions();
                await Future<void>.delayed(const Duration(milliseconds: 600));
                await _refreshSystemStatus();
              },
              child: Text((_optionalPerms['contacts'] == true && _optionalPerms['callPhone'] == true) ? 'Ready' : 'Enable'),
            ),
          ),
          ListTile(
            leading: Icon(
              (_optionalPerms['accessibility'] == true)
                  ? Icons.touch_app_outlined
                  : Icons.accessibility_new_outlined,
              color: (_optionalPerms['accessibility'] == true) ? const Color(0xFF9CD4B8) : const Color(0xFFE5B980),
            ),
            title: const Text('Screen-Action Automation (Optional Mode 6B)'),
            subtitle: const Text(
              'Lets NOVA read buttons on screen and tap Send/Next hands-free. If greyed out on Android 13+, tap App Info → ⋮ → Allow restricted settings.',
            ),
            trailing: OutlinedButton(
              onPressed: () async {
                await widget.bridge.openAccessibilitySettings();
                await Future<void>.delayed(const Duration(milliseconds: 600));
                await _refreshSystemStatus();
              },
              child: Text((_optionalPerms['accessibility'] == true) ? 'On' : 'Open'),
            ),
          ),
          const Divider(height: 32),
          Text('Antigravity IDE Live Bridge', style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 6),
          const Text(
            'Run "python3 ide-bridge/nova_ide_bridge.py" in your Mac Antigravity workspace, then enter its Wi-Fi URL below to mirror workflows live.',
            style: TextStyle(fontSize: 12.5, color: Color(0xFF94A3B8)),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _ideUrlController,
            keyboardType: TextInputType.url,
            decoration: const InputDecoration(
              labelText: 'Mac IDE Bridge URL (e.g. http://192.168.1.5:8765)',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              FilledButton.tonal(
                onPressed: _testingBridge ? null : _testAndSaveIdeBridge,
                child: Text(_testingBridge ? 'Testing...' : 'Save & Test IDE Link'),
              ),
              OutlinedButton.icon(
                onPressed: () async {
                  final messenger = ScaffoldMessenger.of(context);
                  final md = await widget.bridge.exportWorkflowMarkdown();
                  await Clipboard.setData(ClipboardData(text: md));
                  messenger.showSnackBar(
                    const SnackBar(content: Text('Workflow trace copied as Markdown for Antigravity IDE.')),
                  );
                },
                icon: const Icon(Icons.copy_all_outlined, size: 17),
                label: const Text('Copy Workflow Trace'),
              ),
            ],
          ),
          if (_bridgeStatus != null) ...[
            const SizedBox(height: 6),
            Text(_bridgeStatus!, style: const TextStyle(fontSize: 12.5, color: Color(0xFF96C7F8))),
          ],
          const Divider(height: 32),
          Text('Updates & Version', style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 8),
          ListTile(
            leading: const Icon(Icons.system_update_outlined),
            title: Text('NOVA by Arpit · v$_appVersion'),
            subtitle: Text(
              _updateResult?.message ??
                  'Signed with your permanent release key — future APKs install right over this app.',
            ),
            trailing: FilledButton.tonal(
              onPressed: _checkingUpdate ? null : _checkForUpdates,
              child: Text(_checkingUpdate ? 'Checking…' : 'Check'),
            ),
          ),
          if (_updateResult?.updateAvailable == true)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: FilledButton.icon(
                onPressed: () => widget.bridge.openWebsite(_updateResult!.downloadUrl),
                icon: const Icon(Icons.download_outlined),
                label: Text('Download v${_updateResult!.latestVersion} APK'),
              ),
            ),
          ListTile(
            leading: const Icon(Icons.stop_circle_outlined),
            title: const Text('Stop Background Service'),
            subtitle: const Text('Pause background notification & microphone until reopened.'),
            onTap: () async {
              final messenger = ScaffoldMessenger.of(context);
              await widget.bridge.stopBackgroundService();
              messenger.showSnackBar(
                const SnackBar(content: Text('Background listening stopped.')),
              );
            },
          ),
          const Divider(height: 32),
          Text('Gemini API Key (Android Keystore)', style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 8),
          TextField(
            controller: _newKeyController,
            obscureText: true,
            decoration: const InputDecoration(
              labelText: 'Replace Gemini API Key (AIza... or AQ....)',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 8),
          OutlinedButton(
            onPressed: _updateApiKey,
            child: const Text('Verify & Update Key'),
          ),
          const Divider(height: 32),
          Text(
            'Response Speed (${_current.latencyHistory.length} turns, avg ${avgMs.toStringAsFixed(0)} ms)',
            style: Theme.of(context).textTheme.titleMedium,
          ),
          const SizedBox(height: 8),
          if (_current.latencyHistory.isEmpty)
            const Text('No voice turns logged yet.')
          else
            ..._current.latencyHistory.reversed.take(6).map(
                  (r) => ListTile(
                    dense: true,
                    leading: Icon(r.routeType == 'smart_helper' ? Icons.psychology : Icons.bolt),
                    title: Text('${r.firstAudioMs} ms (${r.routeType})'),
                    subtitle: Text(
                      r.helperMs != null ? '3.8 Flash helper: ${r.helperMs} ms' : 'Gemini 4 Live direct',
                    ),
                  ),
                ),
          const Divider(height: 32),
          ListTile(
            leading: const Icon(Icons.privacy_tip_outlined),
            title: const Text('Plain-Words Privacy Policy'),
            onTap: () {
              Navigator.of(context).push(
                MaterialPageRoute(builder: (_) => const PrivacyPolicyScreen()),
              );
            },
          ),
          ListTile(
            leading: const Icon(Icons.bug_report_outlined),
            title: const Text('Report a Problem'),
            onTap: _showReportProblemDialog,
          ),
          ListTile(
            leading: Icon(Icons.delete_forever, color: Theme.of(context).colorScheme.error),
            title: Text(
              'Delete My Data',
              style: TextStyle(color: Theme.of(context).colorScheme.error, fontWeight: FontWeight.w600),
            ),
            onTap: _confirmDeleteAllData,
          ),
        ],
      ),
    );
  }
}
