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
    this.wakeThreshold = 0.45,
    this.muted = false,
    this.preferredLiveModel = 'gemini-4-live',
    this.preferredHelperModel = 'gemini-3.8-flash',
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
        wakeThreshold: (map['wakeThreshold'] as num?)?.toDouble() ?? 0.55,
        muted: map['muted'] as bool? ?? false,
        preferredLiveModel: (map['preferredLiveModel'] as String?)?.trim().isNotEmpty == true
            ? (map['preferredLiveModel'] as String).trim()
            : 'gemini-4-live',
        preferredHelperModel: (map['preferredHelperModel'] as String?)?.trim().isNotEmpty == true
            ? (map['preferredHelperModel'] as String).trim()
            : 'gemini-3.8-flash',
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
