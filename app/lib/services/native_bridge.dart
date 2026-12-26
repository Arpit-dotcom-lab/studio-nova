import 'dart:async';
import 'package:flutter/services.dart';

class NativeBridge {
  static const MethodChannel _channel = MethodChannel('com.studionova/native');
  static const EventChannel _events = EventChannel('com.studionova/audio_events');

  Stream<Map<String, dynamic>>? _eventStream;

  Stream<Map<String, dynamic>> get audioEvents {
    _eventStream ??= _events.receiveBroadcastStream().map((raw) {
      if (raw is Map) {
        return raw.map((k, v) => MapEntry(k.toString(), v));
      }
      return <String, dynamic>{};
    });
    return _eventStream!;
  }

  Future<void> saveApiKey(String apiKey) async {
    await _channel.invokeMethod('saveApiKey', {'apiKey': apiKey});
  }

  Future<String?> loadApiKey() async {
    return await _channel.invokeMethod<String>('loadApiKey');
  }

  Future<void> saveSettingsJson(String json) async {
    await _channel.invokeMethod('saveSettingsJson', {'json': json});
  }

  Future<String?> loadSettingsJson() async {
    return await _channel.invokeMethod<String>('loadSettingsJson');
  }

  Future<void> deleteAllData() async {
    await _channel.invokeMethod('deleteAllData');
  }

  Future<bool> hasMicPermission() async {
    return (await _channel.invokeMethod<bool>('hasMicPermission')) ?? false;
  }

  Future<bool> requestPermissions() async {
    return (await _channel.invokeMethod<bool>('requestPermissions')) ?? false;
  }

  Future<void> startIdleWakeWord() async {
    await _channel.invokeMethod('startIdleWakeWord');
  }

  Future<void> startLiveStreaming() async {
    await _channel.invokeMethod('startLiveStreaming');
  }

  Future<void> stopAudio() async {
    await _channel.invokeMethod('stopAudio');
  }

  Future<void> setMuted(bool muted) async {
    await _channel.invokeMethod('setMuted', {'muted': muted});
  }

  Future<void> setWakeThreshold(double threshold) async {
    await _channel.invokeMethod('setWakeThreshold', {'threshold': threshold});
  }

  Future<void> setWakeWordEnabled(bool enabled) async {
    await _channel.invokeMethod('setWakeWordEnabled', {'enabled': enabled});
  }

  Future<void> playPcm24k(Uint8List bytes) async {
    await _channel.invokeMethod('playPcm24k', {'data': bytes});
  }

  Future<void> flushPlayback() async {
    await _channel.invokeMethod('flushPlayback');
  }

  Future<void> speakCue(String text) async {
    await _channel.invokeMethod('speakCue', {'text': text});
  }

  Future<Map<String, dynamic>> openWebsite(String url) async {
    final res = await _channel.invokeMethod<Map>('openWebsite', {'url': url});
    return _mapResult(res);
  }

  Future<Map<String, dynamic>> openApp(String name) async {
    final res = await _channel.invokeMethod<Map>('openApp', {'name': name});
    return _mapResult(res);
  }

  Future<Map<String, dynamic>> controlVolume(String action, {int? level}) async {
    final res = await _channel.invokeMethod<Map>(
      'controlVolume',
      {'action': action, 'level': ?level},
    );
    return _mapResult(res);
  }

  Future<Map<String, dynamic>> createNote(String title, String body) async {
    final res = await _channel.invokeMethod<Map>(
      'createNote',
      {'title': title, 'body': body},
    );
    return _mapResult(res);
  }

  Future<Map<String, dynamic>> searchFiles(String query) async {
    final res = await _channel.invokeMethod<Map>('searchFiles', {'query': query});
    return _mapResult(res);
  }

  Future<Map<String, dynamic>> httpRequest({
    required String method,
    required String url,
    Map<String, String> headers = const {},
    String? body,
    int timeoutMs = 20000,
  }) async {
    final res = await _channel.invokeMethod<Map>('httpRequest', {
      'method': method,
      'url': url,
      'headers': headers,
      'body': ?body,
      'timeoutMs': timeoutMs,
    });
    return _mapResult(res);
  }

  Future<void> wsConnect({
    required int connId,
    required String url,
    Map<String, String> headers = const {},
  }) async {
    await _channel.invokeMethod('wsConnect', {
      'connId': connId,
      'url': url,
      'headers': headers,
    });
  }

  Future<bool> wsSend(String text) async {
    return (await _channel.invokeMethod<bool>('wsSend', {'text': text})) ?? false;
  }

  Future<void> wsDisconnect() async {
    await _channel.invokeMethod('wsDisconnect');
  }

  Future<bool> startBackgroundService() async {
    return (await _channel.invokeMethod<bool>('startBackgroundService')) ?? false;
  }

  Future<void> stopBackgroundService() async {
    await _channel.invokeMethod('stopBackgroundService');
  }

  Future<bool> isIgnoringBatteryOptimizations() async {
    return (await _channel.invokeMethod<bool>('isIgnoringBatteryOptimizations')) ?? false;
  }

  Future<bool> requestIgnoreBatteryOptimizations() async {
    return (await _channel.invokeMethod<bool>('requestIgnoreBatteryOptimizations')) ?? false;
  }

  Future<bool> canDrawOverlays() async {
    return (await _channel.invokeMethod<bool>('canDrawOverlays')) ?? false;
  }

  Future<bool> requestOverlayPermission() async {
    return (await _channel.invokeMethod<bool>('requestOverlayPermission')) ?? false;
  }

  Future<bool> openAppSettings() async {
    return (await _channel.invokeMethod<bool>('openAppSettings')) ?? false;
  }

  Future<bool> isAssistantRoleHeld() async {
    return (await _channel.invokeMethod<bool>('isAssistantRoleHeld')) ?? false;
  }

  Future<bool> requestAssistantRole() async {
    return (await _channel.invokeMethod<bool>('requestAssistantRole')) ?? false;
  }

  Future<bool> injectLiveContext(String contextText) async {
    return (await _channel.invokeMethod<bool>('injectLiveContext', {'contextText': contextText})) ??
        false;
  }

  Future<Map<String, dynamic>> pickAttachment({String kind = 'any'}) async {
    final res = await _channel.invokeMethod<Map>('pickAttachment', {'kind': kind});
    return _mapResult(res);
  }

  Future<String> getAppVersion() async {
    final res = await _channel.invokeMethod<Map>('getAppVersion');
    return (res?['versionName'] as String?) ?? '1.3.0';
  }

  Future<Map<String, dynamic>> createPdf(String title, String body) async {
    final res = await _channel.invokeMethod<Map>('createPdf', {'title': title, 'body': body});
    return _mapResult(res);
  }

  Future<Map<String, dynamic>> openPdf(String localPath) async {
    final res = await _channel.invokeMethod<Map>('openPdf', {'localPath': localPath});
    return _mapResult(res);
  }

  Future<Map<String, dynamic>> sharePdf(String localPath) async {
    final res = await _channel.invokeMethod<Map>('sharePdf', {'localPath': localPath});
    return _mapResult(res);
  }

  Future<Map<String, dynamic>> toggleFlashlight(bool enabled) async {
    final res = await _channel.invokeMethod<Map>('toggleFlashlight', {'enabled': enabled});
    return _mapResult(res);
  }

  Future<Map<String, dynamic>> getWorkflowSnapshot() async {
    final res = await _channel.invokeMethod<Map>('getWorkflowSnapshot');
    return _mapResult(res);
  }

  Future<String> exportWorkflowMarkdown() async {
    return (await _channel.invokeMethod<String>('exportWorkflowMarkdown')) ?? '';
  }

  Future<Map<String, dynamic>> testIdeBridge(String url) async {
    final res = await _channel.invokeMethod<Map>('testIdeBridge', {'url': url});
    return _mapResult(res);
  }

  Future<Map<String, bool>> hasOptionalPermissions() async {
    final res = await _channel.invokeMethod<Map>('hasOptionalPermissions');
    if (res == null) return {};
    return res.map((k, v) => MapEntry(k.toString(), v == true));
  }

  Future<bool> requestOptionalPermissions() async {
    return (await _channel.invokeMethod<bool>('requestOptionalPermissions')) ?? false;
  }

  Future<Map<String, bool>> requestAllCorePermissions() async {
    final res = await _channel.invokeMethod<Map>('requestAllCorePermissions');
    if (res == null) return {};
    return res.map((k, v) => MapEntry(k.toString(), v == true));
  }

  Future<Map<String, dynamic>?> consumePendingShare() async {
    final res = await _channel.invokeMethod<Map>('consumePendingShare');
    if (res == null) return null;
    return _mapResult(res);
  }

  Future<Map<String, dynamic>> openSystemRedirect(String target) async {
    final res = await _channel.invokeMethod<Map>('openSystemRedirect', {'target': target});
    return _mapResult(res);
  }

  Future<void> startLiveSession({String? assistantName, String? preferredModel}) async {
    await _channel.invokeMethod('startLiveSession', {
      'assistantName': ?assistantName,
      'preferredModel': ?preferredModel,
    });
  }

  Future<void> endLiveSession() async {
    await _channel.invokeMethod('endLiveSession');
  }

  Future<void> sendLiveTextTurn(String text) async {
    await _channel.invokeMethod('sendLiveTextTurn', {'text': text});
  }

  Future<void> resolveConfirmation(bool approved) async {
    await _channel.invokeMethod('resolveConfirmation', {'approved': approved});
  }

  Future<void> interruptPlayback() async {
    await _channel.invokeMethod('interruptPlayback');
  }

  Map<String, dynamic> _mapResult(Map? raw) {
    if (raw == null) return {'ok': false, 'message': 'No native response.'};
    return raw.map((k, v) => MapEntry(k.toString(), v));
  }
}
