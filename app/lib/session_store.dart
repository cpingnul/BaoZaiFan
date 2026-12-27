import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';

/// 本地会话存储：只用 dart:io 写一个 JSON 文件，避免引入平台插件。
/// 保存服务器地址与登录 token；Android 存应用私有目录，Windows 存 %APPDATA%。
/// 电脑端支持多开：每个实例占用一个槽位，各自使用独立的会话文件，互不影响。
class SessionStore {
  static int _slot = 1;

  /// 启动时调用：Windows 上向 runner 申请一个空闲的实例槽位（1 开始）。
  static Future<void> initInstance() async {
    if (!Platform.isWindows) return;
    try {
      const channel = MethodChannel('baozaifan/instance');
      final slot = await channel.invokeMethod<int>('acquireSlot');
      if (slot != null && slot > 0) _slot = slot;
    } catch (_) {
      _slot = 1;
    }
  }

  static String _dirPath() {
    if (Platform.isAndroid) {
      // Directory.systemTemp 通常是 /data/user/0/<包名>/cache，父目录即应用私有目录
      return Directory.systemTemp.parent.path;
    }
    if (Platform.isWindows) {
      final appData = Platform.environment['APPDATA'];
      return (appData != null && appData.isNotEmpty)
          ? '$appData\\Baozaifan'
          : '${Directory.current.path}\\data';
    }
    final home = Platform.environment['HOME'] ?? Directory.current.path;
    return '$home/.baozaifan';
  }

  static String _filePath() {
    final name = _slot == 1 ? 'session.json' : 'session_$_slot.json';
    return '${_dirPath()}${Platform.pathSeparator}$name';
  }

  static Future<Map<String, String>> load() async {
    try {
      final file = File(_filePath());
      if (!await file.exists()) return {};
      final data = jsonDecode(await file.readAsString());
      if (data is Map) {
        return data.map((k, v) => MapEntry(k.toString(), v?.toString() ?? ''));
      }
    } catch (_) {
      // 文件损坏或不存在时视为未登录
    }
    return {};
  }

  static Future<void> save(Map<String, String> values) async {
    try {
      final file = File(_filePath());
      await file.parent.create(recursive: true);
      await file.writeAsString(jsonEncode(values));
    } catch (_) {
      // 写盘失败不影响本次会话
    }
  }
}
