import 'dart:convert';
import 'dart:io';

/// 本地消息缓存：每个账号一个 JSON 文件，保存最近的会话列表与消息记录，
/// 断网 / 重启后进入会话可以直接看到历史消息。
class LocalCache {
  static String _dirPath() {
    if (Platform.isAndroid) {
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

  static File _file(int userId) =>
      File('${_dirPath()}${Platform.pathSeparator}cache_$userId.json');

  static Future<Map<String, dynamic>?> load(int userId) async {
    try {
      final f = _file(userId);
      if (!await f.exists()) return null;
      final data = jsonDecode(await f.readAsString());
      return data is Map ? Map<String, dynamic>.from(data) : null;
    } catch (_) {
      return null;
    }
  }

  static Future<void> save(int userId, Map<String, dynamic> data) async {
    try {
      final f = _file(userId);
      await f.parent.create(recursive: true);
      await f.writeAsString(jsonEncode(data));
    } catch (_) {
      // 写盘失败忽略
    }
  }
}
