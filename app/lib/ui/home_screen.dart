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
  String _statusLine = 'Listening locally for "Nova"...';
  String? _lastTranscript;
  String? _lastError;
  double _micLevel = 0.0;
  PendingConfirmation? _pendingConfirm;
  StreamSubscription<Map<String, dynamic>>? _audioSub;
  final TextEditingController _textController = TextEditingController();
  bool _sendingText = false;

  @override
  void initState() {
    super.initState();
    _settings = widget.settings;
    _liveClient = GeminiLiveClient(
      bridge: widget.bridge,
      smartRouter: widget.smartRouter,
    );

    _liveClient.onStateChanged = (st) async {
      if (!mounted) return;
      setState(() {
        _state = st;
        _statusLine = switch (st) {
          AssistantState.idleWakeWord => 'Listening locally for "${_settings.assistantName}"...',
          AssistantState.listening => 'Listening live (speak or interrupt anytime)...',
          AssistantState.thinking => 'Connecting / Thinking...',
          AssistantState.speaking => 'Speaking...',
          AssistantState.muted => 'Muted (microphone paused)',
          AssistantState.error => 'Tap orb to retry',
        };
      });
      if ((st == AssistantState.idleWakeWord || st == AssistantState.error) &&
          !_settings.muted &&
          _settings.isNovaWakeModelActive) {
        await widget.bridge.startIdleWakeWord();
      }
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
    var granted = await widget.bridge.hasMicPermission();
    if (!granted) {
      granted = await widget.bridge.requestPermissions();
    }
    if (granted) {
      await widget.bridge.startBackgroundService();
    }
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
      if (mounted) {
        setState(() {
          _state = AssistantState.idleWakeWord;
          _statusLine = 'Listening in background for "${_settings.assistantName}"...';
        });
      }
    }
  }

  Future<void> _onNativeAudioEvent(Map<String, dynamic> event) async {
    final type = event['type'] as String?;
    if (type == 'ws_open' || type == 'ws_message' || type == 'ws_closed' || type == 'ws_error') {
      _liveClient.handleNativeEvent(event);
      return;
    }
    if (type == 'mute_changed') {
      final isMuted = event['muted'] as bool? ?? false;
      final next = _settings.copyWith(muted: isMuted);
      if (mounted) {
        setState(() {
          _settings = next;
          _state = isMuted ? AssistantState.muted : AssistantState.idleWakeWord;
          _statusLine = isMuted
              ? 'Muted (microphone paused)'
              : 'Listening in background for "${_settings.assistantName}"...';
        });
      }
      widget.onSettingsChanged(next);
      return;
    }
    if (type == 'mic_level') {
      final lvl = (event['level'] as num?)?.toDouble() ?? 0.0;
      if (mounted) setState(() => _micLevel = lvl);
      return;
    }
    if (type == 'wake_word') {
      if (!_liveClient.isConnected && _state != AssistantState.thinking) {
        await widget.bridge.speakCue('Yes?');
        await _startLiveSession();
      }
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
    setState(() {
      _lastError = null;
      _state = AssistantState.thinking;
      _statusLine = 'Connecting to Gemini Live...';
    });
    await _liveClient.connect(
      apiKey: key,
      assistantName: _settings.assistantName,
      modelId: _settings.preferredLiveModel,
    );
    if (_liveClient.isConnected) {
      _liveClient.markUserTurnStart();
      await widget.bridge.startLiveStreaming();
    } else if (!_settings.muted && _settings.isNovaWakeModelActive) {
      await widget.bridge.startIdleWakeWord();
    }
  }

  Future<void> _sendQuickText() async {
    final prompt = _textController.text.trim();
    if (prompt.isEmpty || _sendingText) return;
    _textController.clear();

    if (_liveClient.isConnected) {
      _liveClient.sendTextTurn(prompt);
      return;
    }

    final key = await widget.bridge.loadApiKey();
    if (key == null || key.isEmpty) {
      setState(() => _lastError = 'No Gemini API key found. Add it in Settings.');
      return;
    }
    setState(() {
      _sendingText = true;
      _lastError = null;
      _state = AssistantState.thinking;
      _statusLine = 'Thinking via ${_settings.preferredHelperModel}...';
    });
    widget.smartRouter.beginNewTurn();
    final res = await widget.smartRouter.runComplexTask(
      apiKey: key,
      taskPrompt: prompt,
      userLanguageHint: 'same language as user',
    );
    if (!mounted) return;
    setState(() {
      _sendingText = false;
      if (res.ok) {
        _lastTranscript = res.text;
        _state = AssistantState.idleWakeWord;
        _statusLine = _settings.isNovaWakeModelActive
            ? 'Listening locally for "${_settings.assistantName}"...'
            : 'Tap orb to talk';
      } else {
        _lastError = res.text;
        _state = AssistantState.error;
        _statusLine = 'Tap orb to retry';
      }
    });
    if (res.ok) {
      await widget.bridge.speakCue(res.text);
      final updatedList = [
        ..._settings.latencyHistory,
        LatencyRecord(
          timestampIso: DateTime.now().toUtc().toIso8601String(),
          routeType: 'smart_helper',
          firstAudioMs: res.durationMs,
          helperMs: res.durationMs,
        ),
      ];
      final trimmed = updatedList.length > 30 ? updatedList.sublist(updatedList.length - 30) : updatedList;
      final next = _settings.copyWith(latencyHistory: trimmed);
      setState(() => _settings = next);
      await widget.bridge.saveSettingsJson(next.toJsonString());
      widget.onSettingsChanged(next);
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
        _micLevel = 0.0;
        _statusLine = 'Muted (microphone paused)';
      });
    } else {
      await _initAudioMode();
    }
  }

  @override
  void dispose() {
    _textController.dispose();
    _audioSub?.cancel();
    _liveClient.disconnect();
    // Keep NovaBackgroundService running when user closes the window!
    if (!_settings.muted && _settings.isNovaWakeModelActive) {
      widget.bridge.startIdleWakeWord();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isLive = _liveClient.isConnected;
    final latestMs = _settings.latencyHistory.isNotEmpty
        ? _settings.latencyHistory.last.firstAudioMs
        : null;
    final orbSize = 164.0 + (_settings.muted ? 0.0 : _micLevel * 22.0);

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
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 16),
          child: Column(
            children: [
              Text(_statusLine, textAlign: TextAlign.center, style: Theme.of(context).textTheme.titleMedium),
              const Spacer(),
              GestureDetector(
                onTap: () async {
                  if (_state == AssistantState.speaking) {
                    await widget.bridge.flushPlayback();
                    _liveClient.markUserTurnStart();
                  } else if (isLive) {
                    await _endLiveToIdle();
                  } else {
                    await _startLiveSession();
                  }
                },
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 140),
                  width: orbSize,
                  height: orbSize,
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
                    size: 62,
                    color: scheme.onPrimaryContainer,
                  ),
                ),
              ),
              const SizedBox(height: 14),
              Text(
                isLive ? 'Tap orb to interrupt or sleep' : 'Say "${_settings.assistantName}" or tap orb',
                style: Theme.of(context).textTheme.bodySmall,
              ),
              if (!_settings.muted) ...[
                const SizedBox(height: 10),
                SizedBox(
                  width: 140,
                  child: LinearProgressIndicator(
                    value: _micLevel,
                    minHeight: 4,
                    borderRadius: BorderRadius.circular(4),
                  ),
                ),
              ],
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
                Container(
                  width: double.infinity,
                  margin: const EdgeInsets.only(bottom: 8),
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: scheme.surfaceContainerHigh,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text(_lastTranscript!, maxLines: 4, overflow: TextOverflow.ellipsis),
                ),
              if (_lastError != null)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Text(
                    _lastError!,
                    style: TextStyle(color: scheme.error),
                    textAlign: TextAlign.center,
                  ),
                ),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _textController,
                      textInputAction: TextInputAction.send,
                      onSubmitted: (_) => _sendQuickText(),
                      decoration: const InputDecoration(
                        hintText: 'Or type a quick question...',
                        isDense: true,
                        border: OutlineInputBorder(),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  IconButton.filledTonal(
                    onPressed: _sendingText ? null : _sendQuickText,
                    icon: const Icon(Icons.send),
                  ),
                ],
              ),
              const SizedBox(height: 10),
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
