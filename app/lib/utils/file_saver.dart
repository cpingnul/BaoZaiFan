import 'dart:io';

import 'package:flutter/services.dart';

String _safeName(String name) {
  var n = name.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_').trim();
  if (n.isEmpty) n = 'file';
  return n;
}

/// 保存下载的文件，返回保存后的位置；用户取消时返回 null。
/// Windows：弹出系统「另存为」对话框让用户选择文件夹；
/// Android：保存到系统固定的「下载」目录；
/// 其它桌面平台：保存到 ~/Downloads。
Future<String?> saveDownloadedFile(String name, List<int> bytes) async {
  final safe = _safeName(name);
  if (Platform.isAndroid || Platform.isWindows) {
    const channel = MethodChannel('baozaifan/image_picker');
    return channel.invokeMethod<String>('saveFile', {
      'name': safe,
      'bytes': Uint8List.fromList(bytes),
    });
  }
  String dirPath;
  final home = Platform.environment['HOME'] ?? Directory.current.path;
  dirPath = '$home${Platform.pathSeparator}Downloads';
  var dir = Directory(dirPath);
  try {
    if (!await dir.exists()) await dir.create(recursive: true);
  } catch (_) {
    dir = Directory.current;
  }
  final dot = safe.lastIndexOf('.');
  final base = dot > 0 ? safe.substring(0, dot) : safe;
  final ext = dot > 0 ? safe.substring(dot) : '';
  var file = File('${dir.path}${Platform.pathSeparator}$safe');
  var i = 1;
  while (await file.exists()) {
    file = File('${dir.path}${Platform.pathSeparator}$base($i)$ext');
    i++;
  }
  await file.writeAsBytes(bytes);
  return file.path;
}
