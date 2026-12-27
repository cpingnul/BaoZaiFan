import 'dart:io';

import 'package:flutter/services.dart';

/// 选中的本地文件。
class PickedFile {
  final String name;
  final Uint8List bytes;

  const PickedFile({required this.name, required this.bytes});
}

/// 根据文件头猜测图片类型；不是支持的图片时返回 null。
String? guessImageMime(List<int> b) {
  if (b.length >= 8 &&
      b[0] == 0x89 &&
      b[1] == 0x50 &&
      b[2] == 0x4E &&
      b[3] == 0x47) {
    return 'image/png';
  }
  if (b.length >= 3 && b[0] == 0xFF && b[1] == 0xD8 && b[2] == 0xFF) {
    return 'image/jpeg';
  }
  if (b.length >= 6 &&
      b[0] == 0x47 &&
      b[1] == 0x49 &&
      b[2] == 0x46 &&
      b[3] == 0x38) {
    return 'image/gif';
  }
  if (b.length >= 12 &&
      b[0] == 0x52 &&
      b[1] == 0x49 &&
      b[2] == 0x46 &&
      b[3] == 0x46 &&
      b[8] == 0x57 &&
      b[9] == 0x45 &&
      b[10] == 0x42 &&
      b[11] == 0x50) {
    return 'image/webp';
  }
  return null;
}

/// 选择一张本地图片并返回其二进制内容；用户取消时返回 null。
/// Windows 走 runner 里的平台通道（系统文件对话框），Android 走 MainActivity 的平台通道。
Future<Uint8List?> pickImageFile() async {
  if (Platform.isWindows || Platform.isAndroid) {
    const channel = MethodChannel('baozaifan/image_picker');
    return channel.invokeMethod<Uint8List>('pickImage');
  }
  throw UnsupportedError('当前平台暂不支持选择图片');
}

/// 选择任意本地文件并返回文件名与内容；用户取消时返回 null。
Future<PickedFile?> pickAnyFile() async {
  if (Platform.isWindows || Platform.isAndroid) {
    const channel = MethodChannel('baozaifan/image_picker');
    final map = await channel.invokeMethod<Map>('pickFile');
    if (map == null) return null;
    final bytes = map['bytes'] as Uint8List?;
    if (bytes == null) return null;
    return PickedFile(
      name: (map['name'] as String?) ?? 'file',
      bytes: bytes,
    );
  }
  throw UnsupportedError('当前平台暂不支持选择文件');
}

/// 拍照（Android：系统相机；Windows：本机摄像头），返回 JPEG 二进制；失败或取消返回 null。
Future<Uint8List?> takePhotoFile() async {
  if (Platform.isAndroid || Platform.isWindows) {
    const channel = MethodChannel('baozaifan/image_picker');
    return channel.invokeMethod<Uint8List>('takePhoto');
  }
  throw UnsupportedError('当前平台暂不支持拍照');
}
