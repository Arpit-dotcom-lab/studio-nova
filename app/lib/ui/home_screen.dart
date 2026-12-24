import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../models/app_settings.dart';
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

  AssistantState _state = AssistantState.idleWakeWord;
  String _statusLine = 'Listening in background for "Nova"...';
  String? _lastTranscript;
  String? _lastError;
  final ValueNotifier<double> _micLevel = ValueNotifier<double>(0.0);
  PendingConfirmation? _pendingConfirm;
  StreamSubscription<Map<String, dynamic>>? _audioSub;
  final TextEditingController _textController = TextEditingController();
  bool _sendingText = false;

  bool get _isLive =>
      _state == AssistantState.listening ||
      _state == AssistantState.thinking ||
      _state == AssistantState.speaking;

  @override
  void initState() {
    super.initState();
    _settings = widget.settings;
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
    switch (type) {
      case 'mic_level':
        _micLevel.value = (event['level'] as num?)?.toDouble() ?? 0.0;
      case 'state':
        final raw = event['state'] as String? ?? 'idleWakeWord';
        final nextState = AssistantState.values.firstWhere(
          (e) => e.name == raw,
          orElse: () => AssistantState.idleWakeWord,
        );
        if (!mounted) return;
        setState(() {
          _state = nextState;
          _statusLine = switch (nextState) {
            AssistantState.idleWakeWord =>
              'Listening in background for "${_settings.assistantName}"...',
            AssistantState.listening => 'Listening live (finish speaking, then pause)...',
            AssistantState.thinking => 'Connecting / Thinking...',
            AssistantState.speaking => 'Speaking...',
            AssistantState.muted => 'Muted (microphone paused)',
            AssistantState.error => 'Tap orb to retry',
          };
        });
      case 'transcript':
        final txt = event['text'] as String?;
        if (txt != null && txt.isNotEmpty && mounted) {
          setState(() => _lastTranscript = txt);
        }
      case 'error':
        final msg = event['message'] as String?;
        if (msg != null && mounted) {
          setState(() => _lastError = msg);
        }
      case 'latency':
        final firstMs = (event['firstAudioMs'] as num?)?.toInt() ?? 0;
        final helperRaw = (event['helperMs'] as num?)?.toInt() ?? -1;
        final routeType = event['routeType'] as String? ?? 'live';
        final record = LatencyRecord(
          timestampIso: DateTime.now().toUtc().toIso8601String(),
          routeType: routeType,
          firstAudioMs: firstMs,
          helperMs: helperRaw >= 0 ? helperRaw : null,
        );
        final updatedList = [..._settings.latencyHistory, record];
        final trimmed =
            updatedList.length > 30 ? updatedList.sublist(updatedList.length - 30) : updatedList;
        final next = _settings.copyWith(latencyHistory: trimmed);
        if (mounted) setState(() => _settings = next);
        await widget.bridge.saveSettingsJson(next.toJsonString());
        widget.onSettingsChanged(next);
      case 'confirm_request':
        if (!mounted) return;
        setState(() {
          _pendingConfirm = PendingConfirmation(
            id: event['id'] as String? ?? '',
            toolName: event['toolName'] as String? ?? '',
            args: const {},
            humanSummary: event['summary'] as String? ?? 'Confirm action',
          );
        });
      case 'mute_changed':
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
    }
  }

  Future<void> _startLiveSession() async {
    if (_settings.muted) return;
    setState(() {
      _lastError = null;
      _state = AssistantState.thinking;
      _statusLine = 'Connecting to Gemini Live...';
    });
    await widget.bridge.startLiveSession(
      assistantName: _settings.assistantName,
      preferredModel: _settings.preferredLiveModel,
    );
  }

  Future<void> _sendQuickText() async {
    final prompt = _textController.text.trim();
    if (prompt.isEmpty || _sendingText) return;
    _textController.clear();

    if (_isLive) {
      await widget.bridge.sendLiveTextTurn(prompt);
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
            ? 'Listening in background for "${_settings.assistantName}"...'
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
      final trimmed =
          updatedList.length > 30 ? updatedList.sublist(updatedList.length - 30) : updatedList;
      final next = _settings.copyWith(latencyHistory: trimmed);
      setState(() => _settings = next);
      await widget.bridge.saveSettingsJson(next.toJsonString());
      widget.onSettingsChanged(next);
    }
  }

  Future<void> _endLiveToIdle() async {
    await widget.bridge.endLiveSession();
    setState(() {
      _state = _settings.muted ? AssistantState.muted : AssistantState.idleWakeWord;
      _statusLine = _settings.muted
          ? 'Muted (microphone paused)'
          : 'Listening in background for "${_settings.assistantName}"...';
    });
  }

  Future<void> _toggleMute() async {
    final nextMuted = !_settings.muted;
    final next = _settings.copyWith(muted: nextMuted);
    setState(() => _settings = next);
    await widget.bridge.saveSettingsJson(next.toJsonString());
    widget.onSettingsChanged(next);
    await widget.bridge.setMuted(nextMuted);

    if (nextMuted) {
      _micLevel.value = 0.0;
      setState(() {
        _state = AssistantState.muted;
        _statusLine = 'Muted (microphone paused)';
      });
    } else {
      await _initAudioMode();
    }
  }

  @override
  void dispose() {
    _textController.dispose();
    _micLevel.dispose();
    _audioSub?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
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
              style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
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
                    await widget.bridge.interruptPlayback();
                  } else if (_isLive) {
                    await _endLiveToIdle();
                  } else {
                    await _startLiveSession();
                  }
                },
                child: ValueListenableBuilder<double>(
                  valueListenable: _micLevel,
                  builder: (context, level, _) {
                    final orbSize = 164.0 + (_settings.muted ? 0.0 : level * 18.0);
                    return Container(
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
                            : (_isLive ? Icons.graphic_eq : Icons.mic),
                        size: 62,
                        color: scheme.onPrimaryContainer,
                      ),
                    );
                  },
                ),
              ),
              const SizedBox(height: 14),
              Text(
                _isLive ? 'Tap orb to interrupt or sleep' : 'Say "${_settings.assistantName}" or tap orb',
                style: Theme.of(context).textTheme.bodySmall,
              ),
              if (!_settings.muted) ...[
                const SizedBox(height: 10),
                SizedBox(
                  width: 160,
                  child: ValueListenableBuilder<double>(
                    valueListenable: _micLevel,
                    builder: (context, level, _) => LinearProgressIndicator(
                      value: level,
                      minHeight: 5,
                      borderRadius: BorderRadius.circular(4),
                    ),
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
                                widget.bridge.resolveConfirmation(false);
                                setState(() => _pendingConfirm = null);
                              },
                              child: const Text('Cancel'),
                            ),
                            const SizedBox(width: 8),
                            FilledButton(
                              onPressed: () {
                                widget.bridge.resolveConfirmation(true);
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
                  if (_isLive)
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
