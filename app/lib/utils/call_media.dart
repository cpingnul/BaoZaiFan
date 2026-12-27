import 'package:flutter/services.dart';

/// 音视频通话的本地采集 / 播放通道。
/// Windows 走 runner 里的 winmm 流式音频 + Media Foundation 摄像头；
/// Android 走 MainActivity 里的 AudioRecord/AudioTrack + Camera2。
const MethodChannel _callChannel = MethodChannel('baozaifan/voice');

/// 开始通话音频（打开麦克风采集和扬声器播放）。
Future<void> startCallAudio() async {
  await _callChannel.invokeMethod('startCallAudio');
}

/// 停止通话音频并释放设备。
Future<void> stopCallAudio() async {
  try {
    await _callChannel.invokeMethod('stopCallAudio');
  } catch (_) {
    // 忽略：设备可能未打开
  }
}

/// 读取自上次调用以来采集到的 PCM 数据（16kHz 单声道 16bit）；没有数据返回 null。
Future<Uint8List?> readCallAudio() async {
  final bytes = await _callChannel.invokeMethod<Uint8List>('readCallAudio');
  if (bytes == null || bytes.isEmpty) return null;
  return bytes;
}

/// 把对端发来的 PCM 数据交给扬声器播放。
Future<void> playCallAudio(Uint8List bytes) async {
  try {
    await _callChannel.invokeMethod('playCallAudio', {'bytes': bytes});
  } catch (_) {
    // 忽略单帧播放失败
  }
}

/// 打开摄像头开始采集视频帧（JPEG）。
Future<void> startCallVideo() async {
  await _callChannel.invokeMethod('startCallVideo');
}

/// 关闭摄像头。
Future<void> stopCallVideo() async {
  try {
    await _callChannel.invokeMethod('stopCallVideo');
  } catch (_) {
    // 忽略
  }
}

/// 读取一张新的视频帧（JPEG）；没有新帧返回 null。
Future<Uint8List?> readCallVideoFrame() async {
  return _callChannel.invokeMethod<Uint8List>('readCallVideoFrame');
}
