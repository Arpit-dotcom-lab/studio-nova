import 'dart:async';
import 'dart:math' as math;
import 'dart:ui';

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

class _HomeScreenState extends State<HomeScreen> with SingleTickerProviderStateMixin {
  late AppSettings _settings;
  late final AnimationController _ambientController;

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
    _ambientController = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 6),
    )..repeat();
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
            AssistantState.listening => 'Listening live — speak naturally, pause to send',
            AssistantState.thinking => 'Thinking...',
            AssistantState.speaking => 'Speaking...',
            AssistantState.muted => 'Muted (microphone paused)',
            AssistantState.error => 'Tap the glass orb to retry',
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
            : 'Tap the glass orb to talk';
      } else {
        _lastError = res.text;
        _state = AssistantState.error;
        _statusLine = 'Tap the glass orb to retry';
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
    _ambientController.dispose();
    _textController.dispose();
    _micLevel.dispose();
    _audioSub?.cancel();
    super.dispose();
  }

  Color _accentForState() {
    return switch (_state) {
      AssistantState.speaking => const Color(0xFF34D399),
      AssistantState.thinking => const Color(0xFFA78BFA),
      AssistantState.listening => const Color(0xFF38BDF8),
      AssistantState.muted => const Color(0xFF64748B),
      AssistantState.error => const Color(0xFFFB7185),
      AssistantState.idleWakeWord => const Color(0xFF60A5FA),
    };
  }

  @override
  Widget build(BuildContext context) {
    final accent = _accentForState();
    final latestMs = _settings.latencyHistory.isNotEmpty
        ? _settings.latencyHistory.last.firstAudioMs
        : null;
    final displayTitle = _settings.assistantName.trim().isEmpty
        ? 'NOVA'
        : _settings.assistantName.trim().toUpperCase();

    return Scaffold(
      backgroundColor: const Color(0xFF060911),
      body: Stack(
        children: [
          // Dynamic ambient Apple liquid aurora mesh
          Positioned.fill(
            child: AnimatedBuilder(
              animation: _ambientController,
              builder: (context, _) {
                final angle = _ambientController.value * 2 * math.pi;
                return Stack(
                  children: [
                    Positioned(
                      top: -110 + math.sin(angle) * 28,
                      left: -70 + math.cos(angle) * 24,
                      child: Container(
                        width: 340,
                        height: 340,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          gradient: RadialGradient(
                            colors: [
                              accent.withValues(alpha: 0.28),
                              Colors.transparent,
                            ],
                          ),
                        ),
                      ),
                    ),
                    Positioned(
                      bottom: -120 + math.cos(angle) * 26,
                      right: -80 + math.sin(angle) * 22,
                      child: Container(
                        width: 360,
                        height: 360,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          gradient: RadialGradient(
                            colors: [
                              const Color(0xFF34D399).withValues(alpha: 0.16),
                              Colors.transparent,
                            ],
                          ),
                        ),
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
          SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(18, 10, 18, 16),
              child: Column(
                children: [
                  // Frosted Apple-glass top header
                  _GlassPanel(
                    radius: 20,
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                    child: Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text.rich(
                                TextSpan(
                                  children: [
                                    TextSpan(
                                      text: displayTitle,
                                      style: const TextStyle(
                                        fontSize: 21,
                                        fontWeight: FontWeight.bold,
                                        letterSpacing: 1.4,
                                        color: Colors.white,
                                      ),
                                    ),
                                    const TextSpan(
                                      text: ' by Arpit',
                                      style: TextStyle(
                                        fontSize: 12,
                                        fontWeight: FontWeight.w500,
                                        color: Color(0xFFCBD5E1),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(height: 1),
                              const Text(
                                "the director's space",
                                style: TextStyle(
                                  fontSize: 11.5,
                                  fontStyle: FontStyle.italic,
                                  color: Color(0xFF94A3B8),
                                ),
                              ),
                            ],
                          ),
                        ),
                        if (latestMs != null)
                          Container(
                            margin: const EdgeInsets.only(right: 6),
                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                            decoration: BoxDecoration(
                              color: accent.withValues(alpha: 0.18),
                              borderRadius: BorderRadius.circular(999),
                              border: Border.all(color: accent.withValues(alpha: 0.35)),
                            ),
                            child: Text(
                              '$latestMs ms',
                              style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                            ),
                          ),
                        IconButton(
                          icon: const Icon(Icons.tune_rounded, color: Colors.white),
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
                  ),
                  const SizedBox(height: 18),
                  // Status pill
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
                    decoration: BoxDecoration(
                      color: Colors.white.withValues(alpha: 0.06),
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(color: Colors.white.withValues(alpha: 0.14)),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          width: 8,
                          height: 8,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: accent,
                            boxShadow: [BoxShadow(color: accent.withValues(alpha: 0.8), blurRadius: 8)],
                          ),
                        ),
                        const SizedBox(width: 8),
                        Flexible(
                          child: Text(
                            _statusLine,
                            textAlign: TextAlign.center,
                            style: const TextStyle(fontSize: 13.5, color: Color(0xFFE2E8F0)),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const Spacer(),
                  // Creative Apple Liquid Glass Mic Orb + Reactive Rings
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
                        final activeLvl = _settings.muted ? 0.0 : level;
                        final ringOuter = 228.0 + activeLvl * 36.0;
                        final ringMid = 196.0 + activeLvl * 24.0;
                        final core = 162.0 + activeLvl * 14.0;

                        return SizedBox(
                          width: 268,
                          height: 268,
                          child: Stack(
                            alignment: Alignment.center,
                            children: [
                              AnimatedContainer(
                                duration: const Duration(milliseconds: 120),
                                width: ringOuter,
                                height: ringOuter,
                                decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  border: Border.all(
                                    color: accent.withValues(alpha: 0.16 + activeLvl * 0.25),
                                    width: 1.4,
                                  ),
                                  gradient: RadialGradient(
                                    colors: [
                                      accent.withValues(alpha: 0.08 + activeLvl * 0.14),
                                      Colors.transparent,
                                    ],
                                  ),
                                ),
                              ),
                              AnimatedContainer(
                                duration: const Duration(milliseconds: 120),
                                width: ringMid,
                                height: ringMid,
                                decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  border: Border.all(
                                    color: Colors.white.withValues(alpha: 0.18 + activeLvl * 0.22),
                                    width: 1.2,
                                  ),
                                  color: accent.withValues(alpha: 0.08),
                                ),
                              ),
                              ClipOval(
                                child: BackdropFilter(
                                  filter: ImageFilter.blur(sigmaX: 22, sigmaY: 22),
                                  child: AnimatedContainer(
                                    duration: const Duration(milliseconds: 120),
                                    width: core,
                                    height: core,
                                    decoration: BoxDecoration(
                                      shape: BoxShape.circle,
                                      gradient: LinearGradient(
                                        begin: Alignment.topLeft,
                                        end: Alignment.bottomRight,
                                        colors: [
                                          Colors.white.withValues(alpha: 0.28),
                                          accent.withValues(alpha: 0.34),
                                          const Color(0xFF0F172A).withValues(alpha: 0.55),
                                        ],
                                      ),
                                      border: Border.all(
                                        color: Colors.white.withValues(alpha: 0.42),
                                        width: 1.6,
                                      ),
                                      boxShadow: [
                                        BoxShadow(
                                          color: accent.withValues(alpha: 0.35 + activeLvl * 0.3),
                                          blurRadius: 34,
                                          spreadRadius: 2,
                                        ),
                                      ],
                                    ),
                                    child: Stack(
                                      alignment: Alignment.center,
                                      children: [
                                        // Top specular glass reflection arc
                                        Positioned(
                                          top: 14,
                                          child: Container(
                                            width: core * 0.52,
                                            height: 22,
                                            decoration: BoxDecoration(
                                              borderRadius: BorderRadius.circular(999),
                                              gradient: LinearGradient(
                                                colors: [
                                                  Colors.white.withValues(alpha: 0.45),
                                                  Colors.white.withValues(alpha: 0.0),
                                                ],
                                                begin: Alignment.topCenter,
                                                end: Alignment.bottomCenter,
                                              ),
                                            ),
                                          ),
                                        ),
                                        Icon(
                                          _settings.muted
                                              ? Icons.mic_off_rounded
                                              : (_isLive ? Icons.graphic_eq_rounded : Icons.mic_rounded),
                                          size: 58,
                                          color: Colors.white,
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        );
                      },
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    _isLive
                        ? 'Tap glass orb to interrupt or sleep'
                        : 'Say "${_settings.assistantName}" or tap glass orb',
                    style: const TextStyle(fontSize: 12.5, color: Color(0xFF94A3B8)),
                  ),
                  if (!_settings.muted) ...[
                    const SizedBox(height: 12),
                    ValueListenableBuilder<double>(
                      valueListenable: _micLevel,
                      builder: (context, level, _) => _GlassWaveformStrip(
                        level: level,
                        accent: accent,
                      ),
                    ),
                  ],
                  const Spacer(),
                  if (_pendingConfirm != null)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: _GlassPanel(
                        radius: 18,
                        tint: const Color(0xFFFB7185).withValues(alpha: 0.16),
                        padding: const EdgeInsets.all(14),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            const Text(
                              'Confirmation Required',
                              style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
                            ),
                            const SizedBox(height: 6),
                            Text(_pendingConfirm!.humanSummary, style: const TextStyle(fontSize: 13)),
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
                    Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: _GlassPanel(
                        radius: 16,
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                        child: Text(
                          _lastTranscript!,
                          maxLines: 3,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 13.5, color: Color(0xFFE2E8F0)),
                        ),
                      ),
                    ),
                  if (_lastError != null)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Text(
                        _lastError!,
                        style: const TextStyle(color: Color(0xFFFB7185), fontSize: 13),
                        textAlign: TextAlign.center,
                      ),
                    ),
                  // Frosted glass quick text & control bar
                  _GlassPanel(
                    radius: 20,
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                    child: Column(
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: TextField(
                                controller: _textController,
                                textInputAction: TextInputAction.send,
                                onSubmitted: (_) => _sendQuickText(),
                                style: const TextStyle(fontSize: 14),
                                decoration: const InputDecoration(
                                  hintText: 'Ask by text or voice...',
                                  isDense: true,
                                  border: InputBorder.none,
                                ),
                              ),
                            ),
                            IconButton.filledTonal(
                              onPressed: _sendingText ? null : _sendQuickText,
                              icon: const Icon(Icons.arrow_upward_rounded, size: 18),
                            ),
                          ],
                        ),
                        const Divider(height: 12, color: Color(0x22FFFFFF)),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                          children: [
                            TextButton.icon(
                              onPressed: _toggleMute,
                              icon: Icon(
                                _settings.muted ? Icons.volume_up_rounded : Icons.mic_off_rounded,
                                size: 18,
                              ),
                              label: Text(_settings.muted ? 'Unmute' : 'Mute'),
                            ),
                            if (_isLive)
                              TextButton.icon(
                                onPressed: _endLiveToIdle,
                                icon: const Icon(Icons.stop_circle_outlined, size: 18),
                                label: const Text('Sleep'),
                              ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _GlassPanel extends StatelessWidget {
  const _GlassPanel({
    required this.child,
    this.radius = 18,
    this.padding = const EdgeInsets.all(12),
    this.tint,
  });

  final Widget child;
  final double radius;
  final EdgeInsetsGeometry padding;
  final Color? tint;

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 20, sigmaY: 20),
        child: Container(
          padding: padding,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(radius),
            color: tint ?? Colors.white.withValues(alpha: 0.08),
            border: Border.all(color: Colors.white.withValues(alpha: 0.16)),
          ),
          child: child,
        ),
      ),
    );
  }
}

class _GlassWaveformStrip extends StatelessWidget {
  const _GlassWaveformStrip({required this.level, required this.accent});

  final double level;
  final Color accent;

  @override
  Widget build(BuildContext context) {
    const weights = [0.35, 0.65, 0.9, 1.0, 0.85, 0.55, 0.95, 0.7, 0.4];
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final w in weights)
          AnimatedContainer(
            duration: const Duration(milliseconds: 110),
            margin: const EdgeInsets.symmetric(horizontal: 3),
            width: 4,
            height: 6 + (level * 22 * w),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(999),
              color: level > 0.04
                  ? accent.withValues(alpha: 0.45 + 0.55 * level)
                  : Colors.white.withValues(alpha: 0.2),
            ),
          ),
      ],
    );
  }
}
