import 'dart:io';

import 'package:flutter/services.dart';

import '../app_state.dart';

/// 录好的一段语音。
class VoiceRecording {
  final String name;
  final Uint8List bytes;
  final int durationSec;

  const VoiceRecording({
    required this.name,
    required this.bytes,
    required this.durationSec,
  });
}

const MethodChannel _voiceChannel = MethodChannel('baozaifan/voice');

/// 开始录音（Windows：winmm waveIn；Android：MediaRecorder）。
Future<void> startVoiceRecord() async {
  await _voiceChannel.invokeMethod('startRecord');
}

/// 停止录音并返回录制结果；失败返回 null。
Future<VoiceRecording?> stopVoiceRecord() async {
  final map = await _voiceChannel.invokeMethod<Map>('stopRecord');
  if (map == null) return null;
  final path = map['path'] as String?;
  final ms = (map['durationMs'] as num?)?.toInt() ?? 0;
  if (path == null || path.isEmpty) return null;
  final file = File(path);
  if (!await file.exists()) return null;
  final bytes = await file.readAsBytes();
  if (bytes.isEmpty) return null;
  final dot = path.lastIndexOf('.');
  final ext = dot >= 0 ? path.substring(dot) : (Platform.isAndroid ? '.m4a' : '.wav');
  final dur = (ms / 1000).round().clamp(1, 120);
  return VoiceRecording(name: 'voice$ext', bytes: bytes, durationSec: dur);
}

/// 播放一条语音消息（下载并缓存到临时目录后调用原生播放器）。
Future<void> playVoiceFile(int fileId, int durationSec) async {
  final ext = Platform.isAndroid ? 'm4a' : 'wav';
  final file = File(
      '${Directory.systemTemp.path}${Platform.pathSeparator}baozaifan_voice_$fileId.$ext');
  if (!await file.exists()) {
    final bytes = await appState.api.downloadFile(fileId);
    await file.writeAsBytes(bytes);
  }
  await _voiceChannel.invokeMethod('playVoice', {'path': file.path});
}

/// 停止当前语音播放。
Future<void> stopVoicePlayback() async {
  try {
    await _voiceChannel.invokeMethod('stopVoice');
  } catch (_) {
    // 忽略平台不支持的情况
  }
}

/// 发本地通知（Android 通知栏；其它平台忽略）。
Future<void> showLocalNotification(String title, String body) async {
  if (!Platform.isAndroid) return;
  try {
    await _voiceChannel.invokeMethod('notify', {'title': title, 'body': body});
  } catch (_) {
    // 通知失败不影响消息接收
  }
}
