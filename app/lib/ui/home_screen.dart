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

class _HomeScreenState extends State<HomeScreen>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  late AppSettings _settings;
  late final AnimationController _ambientController;

  AssistantState _state = AssistantState.idleWakeWord;
  String _statusLine = 'Listening in background for "Nova"...';
  String? _lastTranscript;
  String? _lastError;
  final ValueNotifier<double> _micLevel = ValueNotifier<double>(0.0);
  PendingConfirmation? _pendingConfirm;
  PickedAttachment? _attachment;
  String? _attachmentSummary;
  bool _pickingAttachment = false;
  bool _overlayGranted = true;
  bool _micGranted = true;
  WorkflowSnapshot _workflow = const WorkflowSnapshot();
  bool _workflowExpanded = true;
  Map<String, String>? _lastPdf;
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
    WidgetsBinding.instance.addObserver(this);
    _settings = widget.settings;
    _ambientController = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 9),
    )..repeat();
    _audioSub = widget.bridge.audioEvents.listen(_onNativeAudioEvent);
    _initAudioMode();
    _loadInitialWorkflow();
    _consumeSharedIntake();
  }

  Future<void> _consumeSharedIntake() async {
    final shared = await widget.bridge.consumePendingShare();
    if (shared != null && mounted) {
      await _acceptSharedPayload(shared);
    }
  }

  Future<void> _acceptSharedPayload(Map<String, dynamic> map) async {
    final att = PickedAttachment.fromMap(map);
    if (att == null || !mounted) return;
    setState(() {
      _attachment = att;
      _attachmentSummary = null;
      _lastTranscript = 'Received ${att.name}. Reading & analyzing...';
    });
    await _analyzeAttachedFile(
      attachment: att,
      question: 'Summarize and explain what was shared with me so I can reply or ask questions.',
    );
  }

  Future<void> _openUnifiedSetupPanel() async {
    var perms = await widget.bridge.hasOptionalPermissions();
    if (!mounted) return;
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) {
          final mic = perms['mic'] == true;
          final contacts = perms['contacts'] == true;
          final calls = perms['callPhone'] == true;
          final overlay = perms['overlay'] == true;
          final battery = perms['battery'] == true;

          return Padding(
            padding: const EdgeInsets.fromLTRB(14, 0, 14, 18),
            child: SingleChildScrollView(
              child: _GlassPanel(
                radius: 26,
                padding: const EdgeInsets.all(18),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const Text(
                      'System Access & Direct Redirects',
                      style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: Color(0xFFF3F6FC)),
                    ),
                    const SizedBox(height: 6),
                    const Text(
                      'Grant core permissions together, or jump straight to any Android toggle in 1 tap.',
                      style: TextStyle(fontSize: 12, color: Color(0xFF9AA4B5)),
                    ),
                    const SizedBox(height: 12),
                    FilledButton.icon(
                      onPressed: () async {
                        final next = await widget.bridge.requestAllCorePermissions();
                        if (ctx.mounted) setSheetState(() => perms = next);
                        await _initAudioMode();
                      },
                      icon: Icon(mic && contacts && calls ? Icons.check_circle : Icons.bolt),
                      label: Text(
                        mic && contacts && calls
                            ? 'Mic, Contacts & Calls Allowed'
                            : 'Allow Mic, Contacts & Calls Together',
                      ),
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        const Expanded(
                          child: Text('Siri Floating Glass & Multi-App Switch', style: TextStyle(fontSize: 13)),
                        ),
                        OutlinedButton(
                          onPressed: () async {
                            await widget.bridge.requestOverlayPermission();
                            await Future<void>.delayed(const Duration(milliseconds: 500));
                            final next = await widget.bridge.hasOptionalPermissions();
                            if (ctx.mounted) setSheetState(() => perms = next);
                            await _refreshPermissions();
                          },
                          child: Text(overlay ? 'On' : 'Enable'),
                        ),
                      ],
                    ),
                    Row(
                      children: [
                        const Expanded(
                          child: Text('Keep Wake Listening Awake', style: TextStyle(fontSize: 13)),
                        ),
                        OutlinedButton(
                          onPressed: () async {
                            await widget.bridge.requestIgnoreBatteryOptimizations();
                            await Future<void>.delayed(const Duration(milliseconds: 500));
                            final next = await widget.bridge.hasOptionalPermissions();
                            if (ctx.mounted) setSheetState(() => perms = next);
                          },
                          child: Text(battery ? 'On' : 'Allow'),
                        ),
                      ],
                    ),
                    Row(
                      children: [
                        const Expanded(
                          child: Text('Default Digital Assistant (Power Hold)', style: TextStyle(fontSize: 13)),
                        ),
                        OutlinedButton(
                          onPressed: () => widget.bridge.requestAssistantRole(),
                          child: const Text('Set'),
                        ),
                      ],
                    ),
                    const Divider(height: 20, color: Color(0x22FFFFFF)),
                    const Text(
                      'Direct Android System Redirects',
                      style: TextStyle(fontSize: 12, color: Color(0xFF9AA4B5)),
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (final item in const [
                          ('App Permissions', 'app_permissions'),
                          ('Sound & DND', 'dnd'),
                          ('Display & Brightness', 'display'),
                          ('Bluetooth', 'bluetooth'),
                          ('Wi-Fi', 'wifi'),
                          ('Notifications', 'notifications'),
                          ('Location', 'location'),
                        ])
                          ActionChip(
                            label: Text(item.$1, style: const TextStyle(fontSize: 11.5)),
                            onPressed: () => widget.bridge.openSystemRedirect(item.$2),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Future<void> _loadInitialWorkflow() async {
    final snap = await widget.bridge.getWorkflowSnapshot();
    if (!mounted) return;
    final wf = WorkflowSnapshot.fromMap(snap);
    if (wf.hasSteps) {
      setState(() => _workflow = wf);
    }
  }

  Future<void> _switchMode(String nextMode) async {
    if (_settings.assistantMode == nextMode) return;
    final next = _settings.copyWith(assistantMode: nextMode);
    setState(() => _settings = next);
    await widget.bridge.saveSettingsJson(next.toJsonString());
    widget.onSettingsChanged(next);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _refreshPermissions();
    }
  }

  Future<void> _refreshPermissions() async {
    final mic = await widget.bridge.hasMicPermission();
    final overlay = await widget.bridge.canDrawOverlays();
    if (!mounted) return;
    final micJustGranted = mic && !_micGranted;
    setState(() {
      _micGranted = mic;
      _overlayGranted = overlay;
    });
    if (micJustGranted) {
      await _initAudioMode();
    }
  }

  Future<void> _initAudioMode() async {
    var granted = await widget.bridge.hasMicPermission();
    if (!granted) {
      granted = await widget.bridge.requestPermissions();
    }
    final overlay = await widget.bridge.canDrawOverlays();
    if (mounted) {
      setState(() {
        _micGranted = granted;
        _overlayGranted = overlay;
      });
    }
    if (granted) {
      await widget.bridge.startBackgroundService();
    }
    await widget.bridge.setWakeThreshold(_settings.wakeThreshold);
    await widget.bridge.setWakeWordEnabled(_settings.isWakeWordActive);
    await widget.bridge.setMuted(_settings.muted);
    if (_settings.muted) {
      if (mounted) {
        setState(() {
          _state = AssistantState.muted;
          _statusLine = 'Muted (microphone paused)';
        });
      }
      return;
    }
    if (_settings.isWakeWordActive && granted) {
      await widget.bridge.startIdleWakeWord();
      if (mounted) {
        setState(() {
          _state = AssistantState.idleWakeWord;
          _statusLine = 'Listening in background for "${_settings.assistantName}"...';
        });
      }
    } else if (!granted && mounted) {
      setState(() {
        _statusLine = 'Tap "Allow Mic" below or ask by typing / attaching files';
      });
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
            AssistantState.error => 'Tap the glass lens to retry',
          };
        });
      case 'transcript':
        final txt = event['text'] as String?;
        if (txt != null && txt.isNotEmpty && mounted) {
          setState(() => _lastTranscript = txt);
        }
      case 'workflow_update':
        if (!mounted) return;
        setState(() {
          _workflow = WorkflowSnapshot.fromMap(event);
        });
      case 'pdf_created':
        if (!mounted) return;
        setState(() {
          _lastPdf = {
            'fileName': event['fileName']?.toString() ?? 'Document.pdf',
            'localPath': event['localPath']?.toString() ?? '',
            'downloadsPath': event['downloadsPath']?.toString() ?? '',
          };
        });
      case 'shared_content':
        final attMap = event['attachment'];
        if (attMap is Map) {
          _acceptSharedPayload(attMap.map((k, v) => MapEntry(k.toString(), v)));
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

  Future<void> _openAttachmentSheet() async {
    if (_pickingAttachment || _sendingText) return;
    final selectedKind = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (ctx) => Padding(
        padding: const EdgeInsets.fromLTRB(14, 0, 14, 18),
        child: _GlassPanel(
          radius: 26,
          padding: const EdgeInsets.fromLTRB(18, 14, 18, 18),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(
                child: Container(
                  width: 36,
                  height: 4,
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: 0.24),
                    borderRadius: BorderRadius.circular(999),
                  ),
                ),
              ),
              const SizedBox(height: 14),
              const Text(
                'Attach to Analyze',
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w600,
                  color: Color(0xFFF3F6FC),
                ),
              ),
              const SizedBox(height: 4),
              const Text(
                'Photos are automatically compressed & stripped of EXIF before upload.',
                style: TextStyle(fontSize: 12, color: Color(0xFF9AA4B5)),
              ),
              const SizedBox(height: 12),
              _AttachmentOptionTile(
                icon: Icons.photo_library_outlined,
                title: 'Photo (Auto-Optimized)',
                subtitle: 'JPEG downscale up to 1280px for crisp, low-data analysis',
                onTap: () => Navigator.of(ctx).pop('image'),
              ),
              _AttachmentOptionTile(
                icon: Icons.picture_as_pdf_outlined,
                title: 'PDF Document',
                subtitle: 'Scripts, shot lists, briefs, contracts (up to 10 MB)',
                onTap: () => Navigator.of(ctx).pop('pdf'),
              ),
              _AttachmentOptionTile(
                icon: Icons.description_outlined,
                title: 'Text, Code or Notes File',
                subtitle: 'Any .txt, .md, .csv, .json, or .srt subtitle file',
                onTap: () => Navigator.of(ctx).pop('any'),
              ),
            ],
          ),
        ),
      ),
    );
    if (selectedKind == null) return;
    await _pickAndAnalyzeAttachment(selectedKind);
  }

  Future<void> _pickAndAnalyzeAttachment(String kind) async {
    setState(() {
      _pickingAttachment = true;
      _lastError = null;
    });
    final res = await widget.bridge.pickAttachment(kind: kind);
    if (!mounted) return;

    if (res['ok'] != true) {
      setState(() {
        _pickingAttachment = false;
        if (res['cancelled'] != true) {
          _lastError = (res['error'] as String?) ?? 'Could not attach that file.';
        }
      });
      return;
    }

    final attachment = PickedAttachment.fromMap(res);
    if (attachment == null) {
      setState(() {
        _pickingAttachment = false;
        _lastError = 'Unsupported attachment format.';
      });
      return;
    }

    setState(() {
      _pickingAttachment = false;
      _attachment = attachment;
      _attachmentSummary = null;
      _lastTranscript = 'Attached ${attachment.name} (${attachment.sizeSummary}). Analyzing...';
    });

    await _analyzeAttachedFile(
      attachment: attachment,
      question: _textController.text.trim().isEmpty
          ? 'Recognize what is inside this file/photo, summarize the important details, and get ready for my questions.'
          : _textController.text.trim(),
      clearInputIfSubmitted: _textController.text.trim().isNotEmpty,
    );
  }

  Future<void> _analyzeAttachedFile({
    required PickedAttachment attachment,
    required String question,
    bool clearInputIfSubmitted = false,
  }) async {
    final key = await widget.bridge.loadApiKey();
    if (key == null || key.isEmpty) {
      if (mounted) {
        setState(() => _lastError = 'No Gemini API key found. Add it in Settings.');
      }
      return;
    }
    if (clearInputIfSubmitted) {
      _textController.clear();
    }

    setState(() {
      _sendingText = true;
      _lastError = null;
      _state = AssistantState.thinking;
      _statusLine = 'Analyzing ${attachment.name}...';
    });

    final res = await widget.smartRouter.analyzeAttachment(
      apiKey: key,
      attachment: attachment,
      question: question,
      userLanguageHint: 'same language as user',
    );
    if (!mounted) return;

    setState(() {
      _sendingText = false;
      if (res.ok) {
        _attachmentSummary = res.text;
        _lastTranscript = res.text;
        _state = _isLive ? _state : AssistantState.idleWakeWord;
        _statusLine = _settings.isWakeWordActive
            ? 'Listening in background for "${_settings.assistantName}"...'
            : 'Ask a question about ${attachment.name}';
      } else {
        _lastError = res.text;
        _state = AssistantState.error;
        _statusLine = 'Tap the glass lens to retry';
      }
    });

    if (res.ok) {
      await widget.bridge.injectLiveContext('File "${attachment.name}": ${res.text}');
      await widget.bridge.speakCue(res.text);
      await _recordLatency('smart_helper', res.durationMs, res.durationMs);
    }
  }

  Future<void> _clearAttachment() async {
    setState(() {
      _attachment = null;
      _attachmentSummary = null;
    });
    await widget.bridge.injectLiveContext('');
  }

  Future<void> _recordLatency(String routeType, int firstMs, int? helperMs) async {
    final updatedList = [
      ..._settings.latencyHistory,
      LatencyRecord(
        timestampIso: DateTime.now().toUtc().toIso8601String(),
        routeType: routeType,
        firstAudioMs: firstMs,
        helperMs: helperMs,
      ),
    ];
    final trimmed =
        updatedList.length > 30 ? updatedList.sublist(updatedList.length - 30) : updatedList;
    final next = _settings.copyWith(latencyHistory: trimmed);
    if (mounted) setState(() => _settings = next);
    await widget.bridge.saveSettingsJson(next.toJsonString());
    widget.onSettingsChanged(next);
  }

  Future<void> _sendQuickText() async {
    final prompt = _textController.text.trim();
    if (prompt.isEmpty || _sendingText) return;

    if (_attachment != null) {
      await _analyzeAttachedFile(
        attachment: _attachment!,
        question: prompt,
        clearInputIfSubmitted: true,
      );
      return;
    }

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
        _statusLine = _settings.isWakeWordActive
            ? 'Listening in background for "${_settings.assistantName}"...'
            : 'Tap the glass lens to talk';
      } else {
        _lastError = res.text;
        _state = AssistantState.error;
        _statusLine = 'Tap the glass lens to retry';
      }
    });
    if (res.ok) {
      await widget.bridge.speakCue(res.text);
      await _recordLatency('smart_helper', res.durationMs, res.durationMs);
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
    WidgetsBinding.instance.removeObserver(this);
    _ambientController.dispose();
    _textController.dispose();
    _micLevel.dispose();
    _audioSub?.cancel();
    super.dispose();
  }

  Color _accentForState() {
    // Refined macOS Tahoe / Golden Gate titanium + amber + sage optical palette
    return switch (_state) {
      AssistantState.speaking => const Color(0xFF83D9BA),
      AssistantState.thinking => const Color(0xFFE5B980),
      AssistantState.listening => const Color(0xFF96C7F8),
      AssistantState.muted => const Color(0xFF7B8699),
      AssistantState.error => const Color(0xFFEE8B94),
      AssistantState.idleWakeWord => const Color(0xFFA9C1E8),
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
      backgroundColor: const Color(0xFF07090E),
      body: Stack(
        children: [
          // Subtle Golden Gate twilight atmosphere behind smoked Liquid Glass
          Positioned.fill(
            child: Container(
              decoration: const BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    Color(0xFF0A0E16),
                    Color(0xFF07090E),
                    Color(0xFF0C1018),
                  ],
                ),
              ),
            ),
          ),
          Positioned.fill(
            child: AnimatedBuilder(
              animation: _ambientController,
              builder: (context, _) {
                final angle = _ambientController.value * 2 * math.pi;
                return Stack(
                  children: [
                    // Cool Pacific horizon mist
                    Positioned(
                      top: -120 + math.sin(angle) * 18,
                      left: -70 + math.cos(angle) * 16,
                      child: Container(
                        width: 340,
                        height: 340,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          gradient: RadialGradient(
                            colors: [
                              accent.withValues(alpha: 0.16),
                              Colors.transparent,
                            ],
                          ),
                        ),
                      ),
                    ),
                    // Subtle Golden Gate warm dusk refraction
                    Positioned(
                      bottom: -110 + math.cos(angle) * 16,
                      right: -75 + math.sin(angle) * 14,
                      child: Container(
                        width: 350,
                        height: 350,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          gradient: RadialGradient(
                            colors: [
                              const Color(0xFFD68D5B).withValues(alpha: 0.11),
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
              padding: const EdgeInsets.fromLTRB(18, 10, 18, 14),
              child: Column(
                children: [
                  // Tahoe Smoked Glass Header
                  _GlassPanel(
                    radius: 22,
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 11),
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
                                        letterSpacing: 1.8,
                                        color: Color(0xFFF6F8FC),
                                      ),
                                    ),
                                    const TextSpan(
                                      text: ' by Arpit',
                                      style: TextStyle(
                                        fontSize: 12,
                                        fontWeight: FontWeight.w500,
                                        color: Color(0xFFC2CBD9),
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
                                  color: Color(0xFF8C97AA),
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
                              color: Colors.white.withValues(alpha: 0.06),
                              borderRadius: BorderRadius.circular(999),
                              border: Border.all(color: Colors.white.withValues(alpha: 0.16)),
                            ),
                            child: Text(
                              '$latestMs ms',
                              style: const TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w600,
                                color: Color(0xFFDDE4F0),
                              ),
                            ),
                          ),
                        IconButton(
                          tooltip: 'System Access & Redirects',
                          icon: const Icon(Icons.verified_user_outlined, color: Color(0xFFD5DCE8), size: 21),
                          onPressed: _openUnifiedSetupPanel,
                        ),
                        IconButton(
                          icon: const Icon(Icons.tune_rounded, color: Color(0xFFE7ECF5)),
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
                  const SizedBox(height: 14),
                  // Minimal Liquid Status Capsule
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
                    decoration: BoxDecoration(
                      color: Colors.white.withValues(alpha: 0.045),
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(color: Colors.white.withValues(alpha: 0.12)),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          width: 7,
                          height: 7,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: accent,
                            boxShadow: [BoxShadow(color: accent.withValues(alpha: 0.65), blurRadius: 8)],
                          ),
                        ),
                        const SizedBox(width: 8),
                        Flexible(
                          child: Text(
                            _statusLine,
                            textAlign: TextAlign.center,
                            style: const TextStyle(fontSize: 13, color: Color(0xFFDCE3EF)),
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (!_micGranted || !_overlayGranted)
                    Padding(
                      padding: const EdgeInsets.only(top: 10),
                      child: ActionChip(
                        avatar: const Icon(Icons.tune_rounded, size: 15, color: Color(0xFFE5B980)),
                        label: const Text('Permissions Setup (One Tap)', style: TextStyle(fontSize: 12)),
                        onPressed: _openUnifiedSetupPanel,
                      ),
                    ),
                  const Spacer(),
                  // Optical Tahoe Liquid Glass Microphone Lens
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
                        final ringOuter = 212.0 + activeLvl * 26.0;
                        final ringMid = 182.0 + activeLvl * 16.0;
                        final core = 152.0 + activeLvl * 10.0;

                        return SizedBox(
                          width: 248,
                          height: 248,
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
                                    color: Colors.white.withValues(alpha: 0.09 + activeLvl * 0.16),
                                    width: 1.0,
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
                                    color: accent.withValues(alpha: 0.20 + activeLvl * 0.22),
                                    width: 1.1,
                                  ),
                                  gradient: RadialGradient(
                                    colors: [
                                      accent.withValues(alpha: 0.07 + activeLvl * 0.09),
                                      Colors.transparent,
                                    ],
                                  ),
                                ),
                              ),
                              ClipOval(
                                child: BackdropFilter(
                                  filter: ImageFilter.blur(sigmaX: 28, sigmaY: 28),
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
                                          Colors.white.withValues(alpha: 0.18),
                                          const Color(0xFF151B26).withValues(alpha: 0.72),
                                          const Color(0xFF0A0D13).withValues(alpha: 0.88),
                                        ],
                                      ),
                                      border: Border.all(
                                        color: Colors.white.withValues(alpha: 0.34),
                                        width: 1.25,
                                      ),
                                      boxShadow: [
                                        BoxShadow(
                                          color: accent.withValues(alpha: 0.18 + activeLvl * 0.22),
                                          blurRadius: 34,
                                          spreadRadius: 1,
                                        ),
                                      ],
                                    ),
                                    child: Stack(
                                      alignment: Alignment.center,
                                      children: [
                                        // Crisp optical lens rim inside casing
                                        Container(
                                          width: core * 0.82,
                                          height: core * 0.82,
                                          decoration: BoxDecoration(
                                            shape: BoxShape.circle,
                                            border: Border.all(
                                              color: accent.withValues(alpha: 0.22),
                                              width: 1,
                                            ),
                                          ),
                                        ),
                                        // Top specular bevel crescent
                                        Positioned(
                                          top: 10,
                                          child: Container(
                                            width: core * 0.56,
                                            height: 18,
                                            decoration: BoxDecoration(
                                              borderRadius: BorderRadius.circular(999),
                                              gradient: LinearGradient(
                                                colors: [
                                                  Colors.white.withValues(alpha: 0.34),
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
                                              : (_isLive
                                                  ? Icons.graphic_eq_rounded
                                                  : Icons.mic_none_rounded),
                                          size: 50,
                                          color: const Color(0xFFF3F6FC),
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
                        ? 'Tap glass lens to interrupt or sleep'
                        : 'Say "${_settings.assistantName}" or tap glass lens',
                    style: const TextStyle(fontSize: 12, color: Color(0xFF8C97AA)),
                  ),
                  if (!_settings.muted) ...[
                    const SizedBox(height: 10),
                    ValueListenableBuilder<double>(
                      valueListenable: _micLevel,
                      builder: (context, level, _) => _GlassWaveformStrip(
                        level: level,
                        accent: accent,
                      ),
                    ),
                  ],
                  const SizedBox(height: 10),
                  // Quick Mode Switcher Pills (Agent Workflow / Fast Chat / Text & PDF)
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    alignment: WrapAlignment.center,
                    children: [
                      _ModePill(
                        label: 'Agent Workflow',
                        icon: Icons.account_tree_outlined,
                        selected: _settings.assistantMode == 'agent',
                        accent: accent,
                        onTap: () => _switchMode('agent'),
                      ),
                      _ModePill(
                        label: 'Fast Chat',
                        icon: Icons.bolt_outlined,
                        selected: _settings.assistantMode == 'fast',
                        accent: accent,
                        onTap: () => _switchMode('fast'),
                      ),
                      _ModePill(
                        label: 'Text & PDF',
                        icon: Icons.picture_as_pdf_outlined,
                        selected: _settings.assistantMode == 'text',
                        accent: accent,
                        onTap: () => _switchMode('text'),
                      ),
                    ],
                  ),
                  const Spacer(),
                  if (_workflow.hasSteps)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: _GlassPanel(
                        radius: 18,
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            GestureDetector(
                              onTap: () => setState(() => _workflowExpanded = !_workflowExpanded),
                              child: Row(
                                children: [
                                  Icon(
                                    Icons.account_tree_rounded,
                                    size: 16,
                                    color: _workflow.status == 'completed'
                                        ? const Color(0xFF83D9BA)
                                        : (_workflow.status == 'attention'
                                            ? const Color(0xFFEE8B94)
                                            : const Color(0xFFE5B980)),
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                      _workflow.goal.isEmpty ? 'Workflow' : _workflow.goal,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        fontWeight: FontWeight.w600,
                                        fontSize: 13,
                                        color: Color(0xFFF3F6FC),
                                      ),
                                    ),
                                  ),
                                  Icon(
                                    _workflowExpanded ? Icons.expand_less : Icons.expand_more,
                                    size: 18,
                                    color: const Color(0xFF9AA4B5),
                                  ),
                                ],
                              ),
                            ),
                            if (_workflowExpanded) ...[
                              const SizedBox(height: 6),
                              for (final st in _workflow.steps.take(5))
                                Padding(
                                  padding: const EdgeInsets.symmetric(vertical: 2),
                                  child: Row(
                                    children: [
                                      Icon(
                                        st.status == 'done'
                                            ? Icons.check_circle
                                            : (st.status == 'in_progress'
                                                ? Icons.timelapse_rounded
                                                : (st.status == 'failed'
                                                    ? Icons.error_outline
                                                    : Icons.radio_button_unchecked)),
                                        size: 13,
                                        color: st.status == 'done'
                                            ? const Color(0xFF83D9BA)
                                            : (st.status == 'in_progress'
                                                ? const Color(0xFFE5B980)
                                                : (st.status == 'failed'
                                                    ? const Color(0xFFEE8B94)
                                                    : const Color(0xFF7D889B))),
                                      ),
                                      const SizedBox(width: 7),
                                      Expanded(
                                        child: Text(
                                          st.detail.isNotEmpty ? '${st.title} — ${st.detail}' : st.title,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(fontSize: 12, color: Color(0xFFD0D8E6)),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                            ],
                          ],
                        ),
                      ),
                    ),
                  if (_lastPdf != null)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: _GlassPanel(
                        radius: 16,
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                        child: Row(
                          children: [
                            const Icon(Icons.picture_as_pdf_outlined, size: 18, color: Color(0xFFE5B980)),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    _lastPdf!['fileName'] ?? 'Document.pdf',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
                                  ),
                                  Text(
                                    _lastPdf!['downloadsPath'] ?? '',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(fontSize: 11, color: Color(0xFF8C97AA)),
                                  ),
                                ],
                              ),
                            ),
                            TextButton(
                              onPressed: () => widget.bridge.openPdf(_lastPdf!['localPath'] ?? ''),
                              child: const Text('Open'),
                            ),
                            TextButton(
                              onPressed: () => widget.bridge.sharePdf(_lastPdf!['localPath'] ?? ''),
                              child: const Text('Share'),
                            ),
                            IconButton(
                              icon: const Icon(Icons.close, size: 16),
                              onPressed: () => setState(() => _lastPdf = null),
                            ),
                          ],
                        ),
                      ),
                    ),
                  if (_pendingConfirm != null)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: _GlassPanel(
                        radius: 20,
                        tint: const Color(0xFFEE8B94).withValues(alpha: 0.14),
                        padding: const EdgeInsets.all(14),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            const Text(
                              'Confirmation Required',
                              style: TextStyle(fontWeight: FontWeight.w600, fontSize: 14),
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
                      padding: const EdgeInsets.only(bottom: 8),
                      child: _GlassPanel(
                        radius: 18,
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                        child: Row(
                          children: [
                            Expanded(
                              child: Text(
                                _lastTranscript!,
                                maxLines: 4,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(fontSize: 13.5, color: Color(0xFFE3E8F2)),
                              ),
                            ),
                            IconButton(
                              tooltip: 'Save reply as PDF',
                              icon: const Icon(Icons.picture_as_pdf_outlined, size: 18, color: Color(0xFFC2CBD9)),
                              onPressed: () async {
                                final pdfRes = await widget.bridge.createPdf(
                                  'NOVA Summary',
                                  _lastTranscript!,
                                );
                                if (!mounted) return;
                                if (pdfRes['ok'] == true) {
                                  setState(() {
                                    _lastPdf = {
                                      'fileName': pdfRes['fileName']?.toString() ?? 'NOVA_Summary.pdf',
                                      'localPath': pdfRes['localPath']?.toString() ?? '',
                                      'downloadsPath': pdfRes['downloadsPath']?.toString() ?? '',
                                    };
                                  });
                                }
                              },
                            ),
                          ],
                        ),
                      ),
                    ),
                  if (_lastError != null)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: _GlassPanel(
                        radius: 16,
                        tint: const Color(0xFFEE8B94).withValues(alpha: 0.12),
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                        child: Row(
                          children: [
                            Expanded(
                              child: Text(
                                _lastError!,
                                style: const TextStyle(color: Color(0xFFF3A7AF), fontSize: 12.5),
                              ),
                            ),
                            if (_lastError!.toLowerCase().contains('display over other apps'))
                              TextButton(
                                onPressed: () async {
                                  await widget.bridge.requestOverlayPermission();
                                  if (mounted) setState(() => _lastError = null);
                                },
                                child: const Text('Enable'),
                              ),
                          ],
                        ),
                      ),
                    ),
                  // Tahoe Smoked Glass Composer + Attachment Pill
                  _GlassPanel(
                    radius: 24,
                    padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
                    child: Column(
                      children: [
                        if (_attachment != null)
                          Padding(
                            padding: const EdgeInsets.fromLTRB(2, 0, 2, 8),
                            child: Container(
                              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                              decoration: BoxDecoration(
                                color: Colors.white.withValues(alpha: 0.06),
                                borderRadius: BorderRadius.circular(14),
                                border: Border.all(color: Colors.white.withValues(alpha: 0.14)),
                              ),
                              child: Row(
                                children: [
                                  Icon(
                                    _attachment!.isImage
                                        ? Icons.image_outlined
                                        : (_attachment!.isPdf
                                            ? Icons.picture_as_pdf_outlined
                                            : Icons.description_outlined),
                                    size: 16,
                                    color: accent,
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                      '${_attachment!.name} · ${_attachment!.sizeSummary}',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        fontSize: 12,
                                        color: Color(0xFFE2E8F0),
                                      ),
                                    ),
                                  ),
                                  if (_attachmentSummary != null)
                                    const Padding(
                                      padding: EdgeInsets.only(right: 4),
                                      child: Icon(
                                        Icons.check_circle_outline,
                                        size: 14,
                                        color: Color(0xFF83D9BA),
                                      ),
                                    ),
                                  GestureDetector(
                                    onTap: _clearAttachment,
                                    child: const Icon(
                                      Icons.close_rounded,
                                      size: 16,
                                      color: Color(0xFF9AA4B5),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        Row(
                          children: [
                            IconButton.filledTonal(
                              onPressed: (_pickingAttachment || _sendingText)
                                  ? null
                                  : _openAttachmentSheet,
                              tooltip: 'Attach Photo, PDF or File',
                              style: IconButton.styleFrom(
                                backgroundColor: Colors.white.withValues(alpha: 0.08),
                                foregroundColor: const Color(0xFFE2E8F0),
                              ),
                              icon: const Icon(Icons.add_rounded, size: 20),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: TextField(
                                controller: _textController,
                                textInputAction: TextInputAction.send,
                                onSubmitted: (_) => _sendQuickText(),
                                style: const TextStyle(fontSize: 14, color: Color(0xFFF3F6FC)),
                                decoration: InputDecoration(
                                  hintText: _attachment != null
                                      ? 'Ask about ${_attachment!.name}...'
                                      : 'Ask by text, voice, photo or PDF...',
                                  hintStyle: const TextStyle(color: Color(0xFF7D889B)),
                                  isDense: true,
                                  border: InputBorder.none,
                                ),
                              ),
                            ),
                            const SizedBox(width: 6),
                            IconButton.filledTonal(
                              onPressed: _sendingText ? null : _sendQuickText,
                              style: IconButton.styleFrom(
                                backgroundColor: Colors.white.withValues(alpha: 0.14),
                                foregroundColor: Colors.white,
                              ),
                              icon: const Icon(Icons.arrow_upward_rounded, size: 18),
                            ),
                          ],
                        ),
                        const Divider(height: 12, color: Color(0x1EFFFFFF)),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                          children: [
                            TextButton.icon(
                              onPressed: _toggleMute,
                              icon: Icon(
                                _settings.muted ? Icons.volume_up_rounded : Icons.mic_off_rounded,
                                size: 17,
                                color: const Color(0xFFC8D0DE),
                              ),
                              label: Text(
                                _settings.muted ? 'Unmute' : 'Mute',
                                style: const TextStyle(color: Color(0xFFD5DCE8)),
                              ),
                            ),
                            if (_isLive)
                              TextButton.icon(
                                onPressed: _endLiveToIdle,
                                icon: const Icon(
                                  Icons.stop_circle_outlined,
                                  size: 17,
                                  color: Color(0xFFC8D0DE),
                                ),
                                label: const Text(
                                  'Sleep',
                                  style: TextStyle(color: Color(0xFFD5DCE8)),
                                ),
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

class _AttachmentOptionTile extends StatelessWidget {
  const _AttachmentOptionTile({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onTap,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(14),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 6),
        child: Row(
          children: [
            Container(
              width: 38,
              height: 38,
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.08),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: Colors.white.withValues(alpha: 0.14)),
              ),
              child: Icon(icon, size: 19, color: const Color(0xFFE2E8F0)),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: const TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w500,
                      color: Color(0xFFF3F6FC),
                    ),
                  ),
                  const SizedBox(height: 1),
                  Text(
                    subtitle,
                    style: const TextStyle(fontSize: 12, color: Color(0xFF9AA4B5)),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _GlassPanel extends StatelessWidget {
  const _GlassPanel({
    required this.child,
    this.radius = 20,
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
        filter: ImageFilter.blur(sigmaX: 26, sigmaY: 26),
        child: Container(
          padding: padding,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(radius),
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [
                tint ?? Colors.white.withValues(alpha: 0.095),
                tint ?? Colors.white.withValues(alpha: 0.035),
              ],
            ),
            border: Border.all(color: Colors.white.withValues(alpha: 0.16), width: 1.0),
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
    const weights = [0.30, 0.58, 0.85, 1.0, 0.80, 0.52, 0.90, 0.62, 0.34];
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final w in weights)
          AnimatedContainer(
            duration: const Duration(milliseconds: 110),
            margin: const EdgeInsets.symmetric(horizontal: 2.5),
            width: 3,
            height: 5 + (level * 20 * w),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(999),
              color: level > 0.04
                  ? accent.withValues(alpha: 0.50 + 0.50 * level)
                  : Colors.white.withValues(alpha: 0.18),
            ),
          ),
      ],
    );
  }
}

class _ModePill extends StatelessWidget {
  const _ModePill({
    required this.label,
    required this.icon,
    required this.selected,
    required this.accent,
    required this.onTap,
  });

  final String label;
  final IconData icon;
  final bool selected;
  final Color accent;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(999),
          color: selected ? accent.withValues(alpha: 0.18) : Colors.white.withValues(alpha: 0.045),
          border: Border.all(
            color: selected ? accent.withValues(alpha: 0.48) : Colors.white.withValues(alpha: 0.12),
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 13.5, color: selected ? const Color(0xFFF3F6FC) : const Color(0xFF9AA4B5)),
            const SizedBox(width: 5),
            Text(
              label,
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                color: selected ? const Color(0xFFF3F6FC) : const Color(0xFF9AA4B5),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
