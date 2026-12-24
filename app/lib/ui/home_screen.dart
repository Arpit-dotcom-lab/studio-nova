import 'dart:async';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import '../models/app_settings.dart';
import '../services/gemini_live_client.dart';
import '../services/native_bridge.dart';
import '../services/safety_guard.dart';
import '../services/smart_router.dart';
import 'settings_screen.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({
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
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  late AppSettings _settings;
  late GeminiLiveClient _liveClient;

  AssistantState _state = AssistantState.idleWakeWord;
  String _statusLine = 'Waiting for "Nova" (offline)...';
  String? _lastTranscript;
  String? _lastError;
  PendingConfirmation? _pendingConfirm;
  StreamSubscription<Map<String, dynamic>>? _audioSub;

  @override
  void initState() {
    super.initState();
    _settings = widget.settings;
    _liveClient = GeminiLiveClient(
      bridge: widget.bridge,
      smartRouter: widget.smartRouter,
    );

    _liveClient.onStateChanged = (st) {
      if (!mounted) return;
      setState(() {
        _state = st;
        _statusLine = switch (st) {
          AssistantState.idleWakeWord => 'Listening locally for "${_settings.assistantName}"...',
          AssistantState.listening => 'Listening live (speak or interrupt anytime)...',
          AssistantState.thinking => 'Thinking...',
          AssistantState.speaking => 'Speaking...',
          AssistantState.muted => 'Muted (microphone paused)',
          AssistantState.error => 'Connection issue',
        };
      });
    };
    _liveClient.onTranscript = (txt) {
      if (mounted) setState(() => _lastTranscript = txt);
    };
    _liveClient.onError = (err) {
      if (mounted) setState(() => _lastError = err);
    };
    _liveClient.onConfirmationRequested = (conf) {
      if (mounted) setState(() => _pendingConfirm = conf);
    };
    _liveClient.onLatencyLogged = (record) async {
      final updatedList = [..._settings.latencyHistory, record];
      final trimmed = updatedList.length > 30 ? updatedList.sublist(updatedList.length - 30) : updatedList;
      final next = _settings.copyWith(latencyHistory: trimmed);
      setState(() => _settings = next);
      await widget.bridge.saveSettingsJson(next.toJsonString());
      widget.onSettingsChanged(next);
    };

    _audioSub = widget.bridge.audioEvents.listen(_onNativeAudioEvent);
    _initAudioMode();
  }

  Future<void> _initAudioMode() async {
    await widget.bridge.setWakeThreshold(_settings.wakeThreshold);
    await widget.bridge.setWakeWordEnabled(_settings.isNovaWakeModelActive);
    await widget.bridge.setMuted(_settings.muted);
    if (_settings.muted) {
      setState(() {
        _state = AssistantState.muted;
        _statusLine = 'Muted (microphone paused)';
      });
      return;
    }
    if (_settings.isNovaWakeModelActive) {
      await widget.bridge.startIdleWakeWord();
    }
  }

  Future<void> _onNativeAudioEvent(Map<String, dynamic> event) async {
    final type = event['type'] as String?;
    if (type == 'wake_word') {
      await _startLiveSession();
    } else if (type == 'audio_chunk') {
      final data = event['data'];
      if (data is Uint8List) {
        _liveClient.sendAudioChunk(data);
      }
    } else if (type == 'error') {
      if (mounted) {
        setState(() => _lastError = event['message'] as String? ?? 'Audio error');
      }
    }
  }

  Future<void> _startLiveSession() async {
    if (_settings.muted) return;
    final key = await widget.bridge.loadApiKey();
    if (key == null || key.isEmpty) {
      setState(() => _lastError = 'No Gemini API key found. Add it in Settings.');
      return;
    }
    setState(() => _lastError = null);
    await _liveClient.connect(apiKey: key, assistantName: _settings.assistantName);
    if (_liveClient.isConnected) {
      _liveClient.markUserTurnStart();
      await widget.bridge.startLiveStreaming();
    }
  }

  Future<void> _endLiveToIdle() async {
    await _liveClient.disconnect();
    await widget.bridge.flushPlayback();
    if (!_settings.muted && _settings.isNovaWakeModelActive) {
      await widget.bridge.startIdleWakeWord();
      setState(() {
        _state = AssistantState.idleWakeWord;
        _statusLine = 'Listening locally for "${_settings.assistantName}"...';
      });
    } else {
      await widget.bridge.stopAudio();
      setState(() {
        _state = _settings.muted ? AssistantState.muted : AssistantState.idleWakeWord;
        _statusLine = _settings.muted
            ? 'Muted (microphone paused)'
            : 'Tap the orb to talk to ${_settings.assistantName}';
      });
    }
  }

  Future<void> _toggleMute() async {
    final nextMuted = !_settings.muted;
    final next = _settings.copyWith(muted: nextMuted);
    setState(() => _settings = next);
    await widget.bridge.saveSettingsJson(next.toJsonString());
    widget.onSettingsChanged(next);
    await widget.bridge.setMuted(nextMuted);

    if (nextMuted) {
      await _liveClient.disconnect();
      await widget.bridge.stopAudio();
      setState(() {
        _state = AssistantState.muted;
        _statusLine = 'Muted (microphone paused)';
      });
    } else {
      await _initAudioMode();
      setState(() {
        _state = AssistantState.idleWakeWord;
        _statusLine = _settings.isNovaWakeModelActive
            ? 'Listening locally for "${_settings.assistantName}"...'
            : 'Tap the orb to talk to ${_settings.assistantName}';
      });
    }
  }

  @override
  void dispose() {
    _audioSub?.cancel();
    _liveClient.disconnect();
    widget.bridge.stopAudio();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isLive = _liveClient.isConnected;
    final latestMs = _settings.latencyHistory.isNotEmpty
        ? _settings.latencyHistory.last.firstAudioMs
        : null;

    return Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text.rich(
              TextSpan(
                children: [
                  TextSpan(
                    text: _settings.assistantName.trim().isEmpty
                        ? 'Nova'
                        : _settings.assistantName.trim(),
                    style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
                  ),
                  const TextSpan(
                    text: ' by Arpit JR',
                    style: TextStyle(fontSize: 15, fontWeight: FontWeight.w500),
                  ),
                ],
              ),
            ),
            Text(
              "the director's space",
              style: TextStyle(
                fontSize: 12,
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
        actions: [
          if (latestMs != null)
            Center(
              child: Padding(
                padding: const EdgeInsets.only(right: 8),
                child: Chip(label: Text('$latestMs ms')),
              ),
            ),
          IconButton(
            icon: const Icon(Icons.settings),
            onPressed: () {
              Navigator.of(context).push(
                MaterialPageRoute(
                  builder: (_) => SettingsScreen(
                    bridge: widget.bridge,
                    smartRouter: widget.smartRouter,
                    settings: _settings,
                    onSettingsChanged: (next) {
                      setState(() => _settings = next);
                      widget.onSettingsChanged(next);
                    },
                    onDataDeleted: widget.onDataDeleted,
                  ),
                ),
              );
            },
          ),
        ],
      ),
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            children: [
              Text(_statusLine, textAlign: TextAlign.center, style: Theme.of(context).textTheme.titleMedium),
              const Spacer(),
              GestureDetector(
                onTap: () async {
                  if (_state == AssistantState.speaking) {
                    // Tap during speech triggers immediate barge-in interruption
                    await widget.bridge.flushPlayback();
                    _liveClient.markUserTurnStart();
                  } else if (isLive) {
                    await _endLiveToIdle();
                  } else {
                    await _startLiveSession();
                  }
                },
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 250),
                  width: 170,
                  height: 170,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: switch (_state) {
                      AssistantState.speaking => scheme.tertiary,
                      AssistantState.thinking => scheme.secondary,
                      AssistantState.listening => scheme.primary,
                      AssistantState.muted => scheme.surfaceContainerHighest,
                      AssistantState.error => scheme.error,
                      AssistantState.idleWakeWord => scheme.primaryContainer,
                    },
                  ),
                  child: Icon(
                    _settings.muted
                        ? Icons.mic_off
                        : (isLive ? Icons.graphic_eq : Icons.mic),
                    size: 64,
                    color: scheme.onPrimaryContainer,
                  ),
                ),
              ),
              const SizedBox(height: 18),
              Text(
                isLive ? 'Tap orb to interrupt or sleep' : 'Say "${_settings.assistantName}" or tap orb',
                style: Theme.of(context).textTheme.bodySmall,
              ),
              const Spacer(),
              if (_pendingConfirm != null)
                Card(
                  color: scheme.errorContainer.withValues(alpha: 0.4),
                  child: Padding(
                    padding: const EdgeInsets.all(14),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text('Confirmation Required', style: Theme.of(context).textTheme.titleSmall),
                        const SizedBox(height: 6),
                        Text(_pendingConfirm!.humanSummary),
                        const SizedBox(height: 10),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.end,
                          children: [
                            TextButton(
                              onPressed: () {
                                _liveClient.resolvePendingConfirmation(false);
                                setState(() => _pendingConfirm = null);
                              },
                              child: const Text('Cancel'),
                            ),
                            const SizedBox(width: 8),
                            FilledButton(
                              onPressed: () {
                                _liveClient.resolvePendingConfirmation(true);
                                setState(() => _pendingConfirm = null);
                              },
                              child: const Text('Confirm'),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              if (_lastTranscript != null)
                Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: Text(_lastTranscript!, maxLines: 3, overflow: TextOverflow.ellipsis),
                ),
              if (_lastError != null)
                Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: Text(
                    _lastError!,
                    style: TextStyle(color: scheme.error),
                    textAlign: TextAlign.center,
                  ),
                ),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                children: [
                  FilledButton.tonalIcon(
                    onPressed: _toggleMute,
                    icon: Icon(_settings.muted ? Icons.volume_up : Icons.mic_off),
                    label: Text(_settings.muted ? 'Unmute' : 'Mute'),
                  ),
                  if (isLive)
                    OutlinedButton.icon(
                      onPressed: _endLiveToIdle,
                      icon: const Icon(Icons.stop),
                      label: const Text('Sleep'),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
