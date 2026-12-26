import 'dart:convert';

enum AssistantState {
  idleWakeWord,
  listening,
  thinking,
  speaking,
  muted,
  error,
}

class LatencyRecord {
  LatencyRecord({
    required this.timestampIso,
    required this.routeType,
    required this.firstAudioMs,
    this.helperMs,
    this.summary = '',
  });

  final String timestampIso;
  final String routeType; // 'live' or 'smart_helper'
  final int firstAudioMs;
  final int? helperMs;
  final String summary;

  Map<String, dynamic> toJson() => {
        'timestampIso': timestampIso,
        'routeType': routeType,
        'firstAudioMs': firstAudioMs,
        if (helperMs != null) 'helperMs': helperMs,
        'summary': summary,
      };

  factory LatencyRecord.fromJson(Map<String, dynamic> json) => LatencyRecord(
        timestampIso: json['timestampIso'] as String? ?? '',
        routeType: json['routeType'] as String? ?? 'live',
        firstAudioMs: (json['firstAudioMs'] as num?)?.toInt() ?? 0,
        helperMs: (json['helperMs'] as num?)?.toInt(),
        summary: json['summary'] as String? ?? '',
      );
}

class AppSettings {
  AppSettings({
    this.assistantName = 'Nova',
    this.age18Confirmed = false,
    this.regionConfirmed = false,
    this.privacyAccepted = false,
    this.onboardingCompleted = false,
    this.wakeWordEnabled = true,
    this.wakeThreshold = 0.50,
    this.muted = false,
    this.preferredLiveModel = 'gemini-4-live',
    this.preferredHelperModel = 'gemini-3.8-flash',
    this.assistantMode = 'agent',
    this.ideBridgeUrl = '',
    this.latencyHistory = const [],
  });

  final String assistantName;
  final bool age18Confirmed;
  final bool regionConfirmed;
  final bool privacyAccepted;
  final bool onboardingCompleted;
  final bool wakeWordEnabled;
  final double wakeThreshold;
  final bool muted;
  final String preferredLiveModel;
  final String preferredHelperModel;
  final String assistantMode; // 'agent' | 'fast' | 'text'
  final String ideBridgeUrl;
  final List<LatencyRecord> latencyHistory;

  bool get isWakeWordActive => wakeWordEnabled;

  bool get isNovaWakeModelActive =>
      wakeWordEnabled && assistantName.trim().toLowerCase().contains('nova');

  double get averageFirstAudioMs {
    if (latencyHistory.isEmpty) return 0;
    final total = latencyHistory.fold<int>(0, (sum, r) => sum + r.firstAudioMs);
    return total / latencyHistory.length;
  }

  AppSettings copyWith({
    String? assistantName,
    bool? age18Confirmed,
    bool? regionConfirmed,
    bool? privacyAccepted,
    bool? onboardingCompleted,
    bool? wakeWordEnabled,
    double? wakeThreshold,
    bool? muted,
    String? preferredLiveModel,
    String? preferredHelperModel,
    String? assistantMode,
    String? ideBridgeUrl,
    List<LatencyRecord>? latencyHistory,
  }) {
    return AppSettings(
      assistantName: assistantName ?? this.assistantName,
      age18Confirmed: age18Confirmed ?? this.age18Confirmed,
      regionConfirmed: regionConfirmed ?? this.regionConfirmed,
      privacyAccepted: privacyAccepted ?? this.privacyAccepted,
      onboardingCompleted: onboardingCompleted ?? this.onboardingCompleted,
      wakeWordEnabled: wakeWordEnabled ?? this.wakeWordEnabled,
      wakeThreshold: wakeThreshold ?? this.wakeThreshold,
      muted: muted ?? this.muted,
      preferredLiveModel: preferredLiveModel ?? this.preferredLiveModel,
      preferredHelperModel: preferredHelperModel ?? this.preferredHelperModel,
      assistantMode: assistantMode ?? this.assistantMode,
      ideBridgeUrl: ideBridgeUrl ?? this.ideBridgeUrl,
      latencyHistory: latencyHistory ?? this.latencyHistory,
    );
  }

  Map<String, dynamic> toJson() => {
        'assistantName': assistantName,
        'age18Confirmed': age18Confirmed,
        'regionConfirmed': regionConfirmed,
        'privacyAccepted': privacyAccepted,
        'onboardingCompleted': onboardingCompleted,
        'wakeWordEnabled': wakeWordEnabled,
        'wakeThreshold': wakeThreshold,
        'muted': muted,
        'preferredLiveModel': preferredLiveModel,
        'preferredHelperModel': preferredHelperModel,
        'assistantMode': assistantMode,
        'ideBridgeUrl': ideBridgeUrl,
        'latencyHistory': latencyHistory.map((e) => e.toJson()).toList(),
      };

  String toJsonString() => jsonEncode(toJson());

  factory AppSettings.fromJsonString(String? raw) {
    if (raw == null || raw.trim().isEmpty) return AppSettings();
    try {
      final map = jsonDecode(raw) as Map<String, dynamic>;
      final historyRaw = map['latencyHistory'] as List<dynamic>? ?? const [];
      return AppSettings(
        assistantName: (map['assistantName'] as String?)?.trim().isNotEmpty == true
            ? (map['assistantName'] as String).trim()
            : 'Nova',
        age18Confirmed: map['age18Confirmed'] as bool? ?? false,
        regionConfirmed: map['regionConfirmed'] as bool? ?? false,
        privacyAccepted: map['privacyAccepted'] as bool? ?? false,
        onboardingCompleted: map['onboardingCompleted'] as bool? ?? false,
        wakeWordEnabled: map['wakeWordEnabled'] as bool? ?? true,
        wakeThreshold: (map['wakeThreshold'] as num?)?.toDouble() ?? 0.50,
        muted: map['muted'] as bool? ?? false,
        preferredLiveModel: (map['preferredLiveModel'] as String?)?.trim().isNotEmpty == true
            ? (map['preferredLiveModel'] as String).trim()
            : 'gemini-4-live',
        preferredHelperModel: (map['preferredHelperModel'] as String?)?.trim().isNotEmpty == true
            ? (map['preferredHelperModel'] as String).trim()
            : 'gemini-3.8-flash',
        assistantMode: (map['assistantMode'] as String?)?.trim().isNotEmpty == true
            ? (map['assistantMode'] as String).trim()
            : 'agent',
        ideBridgeUrl: (map['ideBridgeUrl'] as String?)?.trim() ?? '',
        latencyHistory: historyRaw
            .whereType<Map<String, dynamic>>()
            .map(LatencyRecord.fromJson)
            .toList(),
      );
    } catch (_) {
      return AppSettings();
    }
  }
}

class WorkflowStepItem {
  const WorkflowStepItem({
    required this.title,
    required this.status,
    this.detail = '',
  });

  final String title;
  final String status; // pending | in_progress | done | failed | skipped
  final String detail;
}

class WorkflowSnapshot {
  const WorkflowSnapshot({
    this.runId = '',
    this.goal = '',
    this.mode = 'agent',
    this.status = 'idle',
    this.steps = const [],
  });

  final String runId;
  final String goal;
  final String mode;
  final String status;
  final List<WorkflowStepItem> steps;

  bool get hasSteps => steps.isNotEmpty;

  factory WorkflowSnapshot.fromMap(Map<String, dynamic> map) {
    final rawSteps = map['steps'] as List<dynamic>? ?? const [];
    final parsed = <WorkflowStepItem>[];
    for (final item in rawSteps) {
      if (item is Map) {
        parsed.add(
          WorkflowStepItem(
            title: item['title']?.toString() ?? '',
            status: item['status']?.toString() ?? 'pending',
            detail: item['detail']?.toString() ?? '',
          ),
        );
      }
    }
    return WorkflowSnapshot(
      runId: map['runId']?.toString() ?? '',
      goal: map['goal']?.toString() ?? '',
      mode: map['mode']?.toString() ?? 'agent',
      status: map['status']?.toString() ?? 'idle',
      steps: parsed,
    );
  }
}
