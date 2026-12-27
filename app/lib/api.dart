import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'models.dart';

class ApiException implements Exception {
  final int status;
  final String message;

  ApiException(this.status, this.message);

  @override
  String toString() => message;
}

class AuthResult {
  final String token;
  final User user;

  const AuthResult({required this.token, required this.user});
}

/// 服务端 REST 客户端。只用 dart:io，不依赖第三方包。
class ApiClient {
  String baseUrl = 'http://127.0.0.1:5000';
  String? token;

  final HttpClient _client = HttpClient()
    ..connectionTimeout = const Duration(seconds: 8);

  String normalizeBaseUrl(String input) {
    var s = input.trim();
    if (s.isEmpty) return 'http://127.0.0.1:5000';
    if (!s.startsWith('http://') && !s.startsWith('https://')) {
      s = 'http://$s';
    }
    while (s.endsWith('/')) {
      s = s.substring(0, s.length - 1);
    }
    return s;
  }

  Uri _uri(String path, [Map<String, String>? query]) {
    final u = Uri.parse('$baseUrl$path');
    if (query == null || query.isEmpty) return u;
    return u.replace(queryParameters: query);
  }

  Future<dynamic> _request(
    String method,
    String path, {
    Map<String, dynamic>? body,
    Map<String, String>? query,
  }) async {
    final req = await _client.openUrl(method, _uri(path, query));
    req.headers.set(HttpHeaders.acceptHeader, 'application/json');
    if (token != null && token!.isNotEmpty) {
      req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
    }
    if (body != null) {
      final bytes = utf8.encode(jsonEncode(body));
      req.headers.contentType = ContentType.json;
      req.contentLength = bytes.length;
      req.add(bytes);
    }

    HttpClientResponse resp;
    try {
      resp = await req.close().timeout(const Duration(seconds: 12));
    } catch (_) {
      throw ApiException(0, '无法连接服务器，请检查服务器地址和网络');
    }

    String text;
    try {
      text = await utf8.decoder.bind(resp).join().timeout(const Duration(seconds: 15));
    } catch (_) {
      throw ApiException(resp.statusCode, '读取服务器响应超时');
    }

    dynamic data;
    if (text.isNotEmpty) {
      try {
        data = jsonDecode(text);
      } catch (_) {
        throw ApiException(resp.statusCode, '服务器返回了无法解析的数据');
      }
    }

    if (resp.statusCode >= 200 && resp.statusCode < 300) {
      return data;
    }
    String msg = '请求失败 (${resp.statusCode})';
    if (data is Map && data['message'] is String) {
      msg = data['message'] as String;
    }
    throw ApiException(resp.statusCode, msg);
  }

  Future<AuthResult> register(String username, String password, String nickname,
      {String inviteCode = ''}) async {
    final data = await _request('POST', '/api/auth/register', body: {
      'username': username,
      'password': password,
      'nickname': nickname,
      'inviteCode': inviteCode,
    }) as Map;
    return AuthResult(
      token: data['token'] as String,
      user: User.fromJson(Map<String, dynamic>.from(data['user'] as Map)),
    );
  }

  Future<AuthResult> login(String username, String password) async {
    final data = await _request('POST', '/api/auth/login', body: {
      'username': username,
      'password': password,
    }) as Map;
    return AuthResult(
      token: data['token'] as String,
      user: User.fromJson(Map<String, dynamic>.from(data['user'] as Map)),
    );
  }

  Future<void> logout() async {
    await _request('POST', '/api/auth/logout');
  }

  Future<User> me() async {
    final data = await _request('GET', '/api/me') as Map;
    return User.fromJson(Map<String, dynamic>.from(data));
  }

  Future<User> updateNickname(String nickname) async {
    final data = await _request('POST', '/api/me/nickname',
        body: {'nickname': nickname}) as Map;
    return User.fromJson(Map<String, dynamic>.from(data));
  }

  Future<User> updateBaozaifanId(String baozaifanId) async {
    final data = await _request('POST', '/api/me/baozaifan-id',
        body: {'baozaifanId': baozaifanId}) as Map;
    return User.fromJson(Map<String, dynamic>.from(data));
  }

  Future<void> changePassword(String oldPassword, String newPassword) async {
    await _request('POST', '/api/me/password', body: {
      'oldPassword': oldPassword,
      'newPassword': newPassword,
    });
  }

  Future<User> uploadAvatar(List<int> bytes, String contentType) async {
    final req = await _client.openUrl('POST', _uri('/api/me/avatar'));
    req.headers.set(HttpHeaders.acceptHeader, 'application/json');
    if (token != null && token!.isNotEmpty) {
      req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
    }
    req.headers.contentType = ContentType.parse(contentType);
    req.contentLength = bytes.length;
    req.add(bytes);

    HttpClientResponse resp;
    try {
      resp = await req.close().timeout(const Duration(seconds: 30));
    } catch (_) {
      throw ApiException(0, '无法连接服务器，请检查服务器地址和网络');
    }
    String text;
    try {
      text = await utf8.decoder.bind(resp).join().timeout(const Duration(seconds: 30));
    } catch (_) {
      throw ApiException(resp.statusCode, '读取服务器响应超时');
    }
    dynamic data;
    if (text.isNotEmpty) {
      try {
        data = jsonDecode(text);
      } catch (_) {
        throw ApiException(resp.statusCode, '服务器返回了无法解析的数据');
      }
    }
    if (resp.statusCode >= 200 && resp.statusCode < 300) {
      return User.fromJson(Map<String, dynamic>.from(data as Map));
    }
    String msg = '上传失败 (${resp.statusCode})';
    if (data is Map && data['message'] is String) {
      msg = data['message'] as String;
    }
    throw ApiException(resp.statusCode, msg);
  }

  Future<User> deleteAvatar() async {
    final data = await _request('DELETE', '/api/me/avatar') as Map;
    return User.fromJson(Map<String, dynamic>.from(data));
  }

  Future<List<User>> searchUsers(String q) async {
    final data = await _request('GET', '/api/users/search', query: {'q': q}) as List;
    return data
        .map((e) => User.fromJson(Map<String, dynamic>.from(e as Map)))
        .toList();
  }

  // ---------------- 好友 ----------------

  Future<List<User>> friends() async {
    final data = await _request('GET', '/api/friends') as List;
    return data
        .map((e) => User.fromJson(Map<String, dynamic>.from(e as Map)))
        .toList();
  }

  Future<List<FriendRequest>> friendRequests() async {
    final data = await _request('GET', '/api/friends/requests') as List;
    return data
        .map((e) => FriendRequest.fromJson(Map<String, dynamic>.from(e as Map)))
        .toList();
  }

  /// 发送好友申请。返回 status：pending（已发送，等待对方同意）或 accepted（对方已申请过，直接成为好友）。
  Future<String> sendFriendRequest(int toUserId, {String message = ''}) async {
    final data = await _request('POST', '/api/friends/requests', body: {
      'toUserId': toUserId,
      'message': message,
    }) as Map;
    return (data['status'] as String?) ?? 'pending';
  }

  Future<User> acceptFriendRequest(int requestId) async {
    final data = await _request('POST', '/api/friends/requests/$requestId/accept') as Map;
    return User.fromJson(Map<String, dynamic>.from(data['friend'] as Map));
  }

  Future<void> rejectFriendRequest(int requestId) async {
    await _request('POST', '/api/friends/requests/$requestId/reject');
  }

  Future<void> deleteFriend(int userId) async {
    await _request('DELETE', '/api/friends/$userId');
  }

  Future<List<Conversation>> conversations() async {
    final data = await _request('GET', '/api/conversations') as List;
    return data
        .map((e) => Conversation.fromJson(Map<String, dynamic>.from(e as Map)))
        .toList();
  }

  Future<void> setPinned(int peerId, bool pinned) async {
    await _request('POST', '/api/conversations/pin',
        body: {'peerId': peerId, 'pinned': pinned});
  }

  Future<void> markConversationUnread(int peerId) async {
    await _request('POST', '/api/conversations/mark-unread',
        body: {'peerId': peerId});
  }

  Future<void> hideConversation(int peerId) async {
    await _request('POST', '/api/conversations/hide', body: {'peerId': peerId});
  }

  Future<void> muteConversation(int peerId, bool muted) async {
    await _request('POST', '/api/conversations/mute',
        body: {'peerId': peerId, 'muted': muted});
  }

  Future<List<Message>> messages(int peerId, {int limit = 50, int beforeId = 0}) async {
    final data = await _request('GET', '/api/messages', query: {
      'peerId': '$peerId',
      'limit': '$limit',
      if (beforeId > 0) 'beforeId': '$beforeId',
    }) as List;
    return data
        .map((e) => Message.fromJson(Map<String, dynamic>.from(e as Map)))
        .toList();
  }

  Future<Message> sendMessage(int toUserId, String content,
      {String kind = 'text', int fileId = 0, int replyToId = 0, int duration = 0}) async {
    final data = await _request('POST', '/api/messages', body: {
      'toUserId': toUserId,
      'content': content,
      'kind': kind,
      'fileId': fileId,
      'replyToId': replyToId,
      'duration': duration,
    }) as Map;
    return Message.fromJson(Map<String, dynamic>.from(data));
  }

  Future<void> markRead(int peerId) async {
    await _request('POST', '/api/messages/read', body: {'peerId': peerId});
  }

  Future<void> clearHistory(int peerId) async {
    await _request('POST', '/api/messages/clear', body: {'peerId': peerId});
  }

  Future<void> recallMessage(int messageId) async {
    await _request('POST', '/api/messages/$messageId/recall');
  }

  /// 上传文件（图片 / 文件），返回文件 id、名称、大小。
  Future<UploadedFile> uploadFile(List<int> bytes, String name,
      {String contentType = 'application/octet-stream'}) async {
    final req = await _client.openUrl('POST', _uri('/api/files', {'name': name}));
    req.headers.set(HttpHeaders.acceptHeader, 'application/json');
    if (token != null && token!.isNotEmpty) {
      req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
    }
    req.headers.contentType = ContentType.parse(contentType);
    req.contentLength = bytes.length;
    req.add(bytes);

    HttpClientResponse resp;
    try {
      resp = await req.close().timeout(const Duration(seconds: 60));
    } catch (_) {
      throw ApiException(0, '无法连接服务器，请检查服务器地址和网络');
    }
    String text;
    try {
      text = await utf8.decoder.bind(resp).join().timeout(const Duration(seconds: 60));
    } catch (_) {
      throw ApiException(resp.statusCode, '读取服务器响应超时');
    }
    dynamic data;
    if (text.isNotEmpty) {
      try {
        data = jsonDecode(text);
      } catch (_) {
        throw ApiException(resp.statusCode, '服务器返回了无法解析的数据');
      }
    }
    if (resp.statusCode >= 200 && resp.statusCode < 300) {
      return UploadedFile.fromJson(Map<String, dynamic>.from(data as Map));
    }
    String msg = '上传失败 (${resp.statusCode})';
    if (data is Map && data['message'] is String) {
      msg = data['message'] as String;
    }
    throw ApiException(resp.statusCode, msg);
  }

  /// 下载文件原始字节。
  Future<List<int>> downloadFile(int fileId) async {
    final req = await _client.openUrl('GET', _uri('/api/files/$fileId'));
    if (token != null && token!.isNotEmpty) {
      req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
    }
    HttpClientResponse resp;
    try {
      resp = await req.close().timeout(const Duration(seconds: 30));
    } catch (_) {
      throw ApiException(0, '无法连接服务器，请检查服务器地址和网络');
    }
    if (resp.statusCode != 200) {
      throw ApiException(resp.statusCode, '下载失败 (${resp.statusCode})');
    }
    try {
      final bytes = <int>[];
      await for (final chunk in resp.timeout(const Duration(seconds: 60))) {
        bytes.addAll(chunk);
      }
      return bytes;
    } catch (_) {
      throw ApiException(resp.statusCode, '下载失败，请重试');
    }
  }

  // ---------------- 群聊 ----------------

  Future<Group> createGroup(String name, List<int> memberIds) async {
    final data = await _request('POST', '/api/groups', body: {
      'name': name,
      'memberIds': memberIds,
    }) as Map;
    return Group.fromJson(Map<String, dynamic>.from(data));
  }

  Future<GroupDetail> groupDetail(int groupId) async {
    final data = await _request('GET', '/api/groups/$groupId') as Map;
    return GroupDetail.fromJson(Map<String, dynamic>.from(data));
  }

  Future<Group> addGroupMembers(int groupId, List<int> userIds) async {
    final data = await _request('POST', '/api/groups/$groupId/members',
        body: {'userIds': userIds}) as Map;
    return Group.fromJson(Map<String, dynamic>.from(data));
  }

  Future<void> removeGroupMember(int groupId, int userId) async {
    await _request('DELETE', '/api/groups/$groupId/members/$userId');
  }

  Future<Group> updateGroupNotice(int groupId, String notice) async {
    final data = await _request('POST', '/api/groups/$groupId/notice',
        body: {'notice': notice}) as Map;
    return Group.fromJson(Map<String, dynamic>.from(data));
  }

  Future<List<GroupMessage>> groupMessages(int groupId,
      {int limit = 50, int beforeId = 0}) async {
    final data = await _request('GET', '/api/groups/$groupId/messages', query: {
      'limit': '$limit',
      if (beforeId > 0) 'beforeId': '$beforeId',
    }) as List;
    return data
        .map((e) => GroupMessage.fromJson(Map<String, dynamic>.from(e as Map)))
        .toList();
  }

  Future<GroupMessage> sendGroupMessage(int groupId, String content,
      {String kind = 'text', int fileId = 0, int replyToId = 0, int duration = 0}) async {
    final data = await _request('POST', '/api/groups/$groupId/messages', body: {
      'content': content,
      'kind': kind,
      'fileId': fileId,
      'replyToId': replyToId,
      'duration': duration,
    }) as Map;
    return GroupMessage.fromJson(Map<String, dynamic>.from(data));
  }

  Future<void> recallGroupMessage(int groupId, int messageId) async {
    await _request('POST', '/api/groups/$groupId/messages/$messageId/recall');
  }

  Future<List<Group>> myGroups() async {
    final data = await _request('GET', '/api/groups') as List;
    return data
        .map((e) => Group.fromJson(Map<String, dynamic>.from(e as Map)))
        .toList();
  }

  Future<Group> renameGroup(int groupId, String name) async {
    final data = await _request('POST', '/api/groups/$groupId/name',
        body: {'name': name}) as Map;
    return Group.fromJson(Map<String, dynamic>.from(data));
  }

  Future<Group> uploadGroupAvatar(int groupId, List<int> bytes, String contentType) async {
    final req = await _client.openUrl('POST', _uri('/api/groups/$groupId/avatar'));
    req.headers.set(HttpHeaders.acceptHeader, 'application/json');
    if (token != null && token!.isNotEmpty) {
      req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
    }
    req.headers.contentType = ContentType.parse(contentType);
    req.contentLength = bytes.length;
    req.add(bytes);
    HttpClientResponse resp;
    try {
      resp = await req.close().timeout(const Duration(seconds: 30));
    } catch (_) {
      throw ApiException(0, '无法连接服务器，请检查服务器地址和网络');
    }
    String text;
    try {
      text = await utf8.decoder.bind(resp).join().timeout(const Duration(seconds: 30));
    } catch (_) {
      throw ApiException(resp.statusCode, '读取服务器响应超时');
    }
    dynamic data;
    if (text.isNotEmpty) {
      try {
        data = jsonDecode(text);
      } catch (_) {
        throw ApiException(resp.statusCode, '服务器返回了无法解析的数据');
      }
    }
    if (resp.statusCode >= 200 && resp.statusCode < 300) {
      return Group.fromJson(Map<String, dynamic>.from(data as Map));
    }
    String msg = '上传失败 (${resp.statusCode})';
    if (data is Map && data['message'] is String) msg = data['message'] as String;
    throw ApiException(resp.statusCode, msg);
  }

  Future<Group> deleteGroupAvatar(int groupId) async {
    final data = await _request('DELETE', '/api/groups/$groupId/avatar') as Map;
    return Group.fromJson(Map<String, dynamic>.from(data));
  }

  Future<Group> transferGroupOwner(int groupId, int userId) async {
    final data = await _request('POST', '/api/groups/$groupId/transfer',
        body: {'userId': userId}) as Map;
    return Group.fromJson(Map<String, dynamic>.from(data));
  }

  Future<void> disbandGroup(int groupId) async {
    await _request('DELETE', '/api/groups/$groupId');
  }

  Future<void> markGroupRead(int groupId) async {
    await _request('POST', '/api/groups/$groupId/read');
  }

  Future<void> clearGroupHistory(int groupId) async {
    await _request('POST', '/api/groups/$groupId/clear');
  }

  Future<void> setGroupPinned(int groupId, bool pinned) async {
    await _request('POST', '/api/groups/$groupId/pin',
        body: {'pinned': pinned});
  }

  Future<void> markGroupUnread(int groupId) async {
    await _request('POST', '/api/groups/$groupId/mark-unread');
  }

  Future<void> hideGroup(int groupId) async {
    await _request('POST', '/api/groups/$groupId/hide');
  }

  Future<void> muteGroup(int groupId, bool muted) async {
    await _request('POST', '/api/groups/$groupId/mute',
        body: {'muted': muted});
  }

  void close() => _client.close(force: true);
}
