import 'dart:async';

import 'package:flutter/foundation.dart';

import 'api.dart';
import 'call_controller.dart';
import 'local_cache.dart';
import 'models.dart';
import 'session_store.dart';
import 'utils/voice.dart';
import 'ws_client.dart';

/// 全局应用状态：登录态、会话、消息缓存、好友关系、群聊、WebSocket 事件处理。
class AppState extends ChangeNotifier {
  final ApiClient api = ApiClient();

  User? me;
  List<Conversation> conversations = [];
  List<User> friends = [];
  List<FriendRequest> friendRequests = [];
  final Map<int, List<Message>> _messages = {};
  final Map<int, List<GroupMessage>> _groupMessages = {};
  final Map<int, bool> _hasMorePrivate = {};
  final Map<int, bool> _hasMoreGroup = {};
  final Map<int, User> peers = {};
  bool wsConnected = false;
  int? activePeerId;
  int? activeGroupId;

  /// 登录页提示（例如账号在其它地方登录被踢下线）。
  String? lastNotice;

  Timer? _cacheTimer;
  Timer? _pendingTimer;
  final List<_PendingSend> _pending = [];

  /// 等待网络恢复后自动重发的消息条数。
  int get pendingCount => _pending.length;

  @override
  void notifyListeners() {
    super.notifyListeners();
    _scheduleCacheSave();
  }

  WsClient? _ws;
  StreamSubscription<Map<String, dynamic>>? _wsSub;

  bool get loggedIn => me != null;

  /// 未读总数（免打扰的会话不计入）。
  int get totalUnread =>
      conversations.fold(0, (s, c) => s + (c.muted ? 0 : c.unread));

  int get pendingFriendRequests => friendRequests.length;

  bool isFriend(int userId) => friends.any((f) => f.id == userId);

  List<Message> messagesFor(int peerId) => _messages[peerId] ?? const [];

  List<GroupMessage> groupMessagesFor(int groupId) =>
      _groupMessages[groupId] ?? const [];

  bool hasMoreMessagesFor(int peerId) => _hasMorePrivate[peerId] ?? false;

  bool hasMoreGroupMessagesFor(int groupId) => _hasMoreGroup[groupId] ?? false;

  String fileUrl(int fileId) => '${api.baseUrl}/api/files/$fileId';

  /// 启动时从本地恢复登录态。返回是否已登录。
  Future<bool> tryRestore() async {
    final saved = await SessionStore.load();
    final savedUrl = saved['serverUrl'];
    if (savedUrl != null && savedUrl.isNotEmpty) {
      api.baseUrl = api.normalizeBaseUrl(savedUrl);
    }
    final savedToken = saved['token'];
    if (savedToken == null || savedToken.isEmpty) return false;

    api.token = savedToken;
    try {
      me = await api.me();
      await _restoreCache();
      _startWs();
      await refreshConversations();
      await refreshSocial();
      notifyListeners();
      return true;
    } catch (_) {
      api.token = null;
      me = null;
      await SessionStore.save({});
      return false;
    }
  }

  Future<void> login(String server, String username, String password) async {
    api.baseUrl = api.normalizeBaseUrl(server);
    lastNotice = null;
    final r = await api.login(username, password);
    await _onAuthenticated(r);
  }

  Future<void> register(
      String server, String username, String password, String nickname,
      {String inviteCode = ''}) async {
    api.baseUrl = api.normalizeBaseUrl(server);
    lastNotice = null;
    final r = await api.register(username, password, nickname,
        inviteCode: inviteCode);
    await _onAuthenticated(r);
  }

  Future<void> _onAuthenticated(AuthResult r) async {
    api.token = r.token;
    me = r.user;
    await SessionStore.save({'serverUrl': api.baseUrl, 'token': r.token});
    await _restoreCache();
    _startWs();
    notifyListeners();
    await refreshConversations();
    await refreshSocial();
  }

  Future<void> logout() async {
    callController.onLoggedOut();
    try {
      if (api.token != null) await api.logout();
    } catch (_) {
      // 服务端不可达时也允许本地退出
    }
    await _stopWs();
    await SessionStore.save({});
    api.token = null;
    me = null;
    conversations = [];
    friends = [];
    friendRequests = [];
    _messages.clear();
    _groupMessages.clear();
    _hasMorePrivate.clear();
    _hasMoreGroup.clear();
    peers.clear();
    activePeerId = null;
    activeGroupId = null;
    wsConnected = false;
    _cacheTimer?.cancel();
    _pendingTimer?.cancel();
    _pending.clear();
    notifyListeners();
  }

  // ---------------- 本地缓存 / 断网重发 / 重连补拉 ----------------

  void _scheduleCacheSave() {
    if (me == null) return;
    _cacheTimer?.cancel();
    _cacheTimer = Timer(const Duration(milliseconds: 800), () {
      unawaited(_saveCacheNow());
    });
  }

  Future<void> _saveCacheNow() async {
    final uid = me?.id;
    if (uid == null) return;
    final msgs = <String, dynamic>{};
    _messages.forEach((k, v) {
      final tail = v.length > 200 ? v.sublist(v.length - 200) : v;
      msgs['$k'] = tail.map((m) => m.toJson()).toList();
    });
    final gmsgs = <String, dynamic>{};
    _groupMessages.forEach((k, v) {
      final tail = v.length > 200 ? v.sublist(v.length - 200) : v;
      gmsgs['$k'] = tail.map((m) => m.toJson()).toList();
    });
    await LocalCache.save(uid, {
      'conversations': conversations.map((c) => c.toJson()).toList(),
      'messages': msgs,
      'groupMessages': gmsgs,
    });
  }

  Future<void> _restoreCache() async {
    final uid = me?.id;
    if (uid == null) return;
    final data = await LocalCache.load(uid);
    if (data == null) return;
    try {
      final convs = ((data['conversations'] as List?) ?? const [])
          .map((e) => Conversation.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList();
      if (convs.isNotEmpty && conversations.isEmpty) conversations = convs;
      for (final c in conversations) {
        final p = c.peer;
        if (p != null) peers.putIfAbsent(p.id, () => p);
      }
      final msgs = data['messages'];
      if (msgs is Map) {
        msgs.forEach((k, v) {
          final id = int.tryParse('$k');
          if (id == null || v is! List) return;
          final list = v
              .map((e) => Message.fromJson(Map<String, dynamic>.from(e as Map)))
              .toList();
          final existing = _messages[id];
          if (existing == null || existing.isEmpty) _messages[id] = list;
        });
      }
      final gmsgs = data['groupMessages'];
      if (gmsgs is Map) {
        gmsgs.forEach((k, v) {
          final id = int.tryParse('$k');
          if (id == null || v is! List) return;
          final list = v
              .map((e) =>
                  GroupMessage.fromJson(Map<String, dynamic>.from(e as Map)))
              .toList();
          final existing = _groupMessages[id];
          if (existing == null || existing.isEmpty) _groupMessages[id] = list;
        });
      }
      notifyListeners();
    } catch (_) {
      // 缓存损坏时忽略
    }
  }

  void _startPendingTimer() {
    if (_pendingTimer != null && _pendingTimer!.isActive) return;
    _pendingTimer = Timer.periodic(const Duration(seconds: 5), (_) {
      if (_pending.isNotEmpty) {
        unawaited(_flushPending());
      } else {
        _pendingTimer?.cancel();
        _pendingTimer = null;
      }
    });
  }

  /// 把网络异常时没发出去的消息重新发一遍。
  Future<void> _flushPending() async {
    if (_pending.isEmpty || api.token == null) return;
    final queue = List<_PendingSend>.of(_pending);
    for (final p in queue) {
      try {
        if (p.isGroup) {
          final msg = await api.sendGroupMessage(p.targetId, p.content,
              kind: p.kind,
              fileId: p.fileId,
              replyToId: p.replyToId,
              duration: p.duration);
          _pending.remove(p);
          _appendGroupMessage(p.targetId, msg);
        } else {
          final msg = await api.sendMessage(p.targetId, p.content,
              kind: p.kind,
              fileId: p.fileId,
              replyToId: p.replyToId,
              duration: p.duration);
          _pending.remove(p);
          _appendMessage(p.targetId, msg);
        }
        notifyListeners();
      } catch (_) {
        break;
      }
    }
    if (_pending.isEmpty) {
      _pendingTimer?.cancel();
      _pendingTimer = null;
    } else {
      _startPendingTimer();
    }
    unawaited(refreshConversations());
  }

  /// 重连成功：刷新好友 / 会话，重新拉当前打开会话的消息（离线补拉），并重发排队消息。
  Future<void> _onReconnected() async {
    await refreshSocial();
    await refreshConversations();
    await _reloadActiveChats();
    await _flushPending();
  }

  Future<void> _reloadActiveChats() async {
    final peerId = activePeerId;
    if (peerId != null) {
      try {
        final list = await api.messages(peerId);
        _hasMorePrivate[peerId] = list.length >= 50;
        final merged = <int, Message>{
          for (final m in list) m.id: m,
          for (final m in (_messages[peerId] ?? const <Message>[])) m.id: m,
        };
        _messages[peerId] = merged.values.toList()
          ..sort((a, b) => a.id.compareTo(b.id));
        notifyListeners();
      } catch (_) {
        // 网络恢复过程中失败，忽略
      }
    }
    final gid = activeGroupId;
    if (gid != null) {
      try {
        final list = await api.groupMessages(gid);
        _hasMoreGroup[gid] = list.length >= 50;
        final merged = <int, GroupMessage>{
          for (final m in list) m.id: m,
          for (final m in (_groupMessages[gid] ?? const <GroupMessage>[])) m.id: m,
        };
        _groupMessages[gid] = merged.values.toList()
          ..sort((a, b) => a.id.compareTo(b.id));
        notifyListeners();
      } catch (_) {
        // 网络恢复过程中失败，忽略
      }
    }
  }

  static String _previewOf(String kind, String content, String fileName) {
    if (kind == 'image') return '[图片]';
    if (kind == 'file') return '[文件] $fileName';
    if (kind == 'voice') return '[语音]';
    if (kind == 'location') return '[位置]';
    final s = content.replaceAll('\n', ' ').trim();
    return s.length <= 60 ? s : '${s.substring(0, 60)}…';
  }

  // ---------------- WebSocket ----------------

  void _startWs() {
    final oldSub = _wsSub;
    final oldWs = _ws;
    _wsSub = null;
    _ws = null;
    oldSub?.cancel();
    unawaited(oldWs?.dispose());

    final token = api.token;
    if (token == null) return;
    final ws = WsClient(baseUrl: api.baseUrl, token: token);
    _ws = ws;
    _wsSub = ws.events.listen(_onWsEvent);
    ws.connect();
  }

  Future<void> _stopWs() async {
    final sub = _wsSub;
    final ws = _ws;
    _wsSub = null;
    _ws = null;
    await sub?.cancel();
    await ws?.dispose();
  }

  /// 通过当前 WebSocket 发送 JSON 消息（通话信令 / 音视频帧）。
  void sendWs(Map<String, dynamic> payload) {
    _ws?.sendJson(payload);
  }

  void _onWsEvent(Map<String, dynamic> evt) {
    final type = (evt['type'] as String?) ?? '';
    final data = evt['data'];

    if (type.startsWith('call_')) {
      callController.handleEvent(
          type, data is Map ? Map<String, dynamic>.from(data) : const {});
      return;
    }

    if (type == 'hello' || type == 'pong') {
      if (!wsConnected) {
        wsConnected = true;
        notifyListeners();
      }
      if (type == 'hello') {
        // 断线重连后：刷新好友 / 会话、补拉当前会话消息、重发排队消息
        unawaited(_onReconnected());
      }
      return;
    }

    if (type == 'session_kicked') {
      unawaited(_handleSessionKicked());
      return;
    }

    if (type == 'friend_request') {
      unawaited(refreshFriendRequests());
      return;
    }

    if (type == 'friend_accepted') {
      unawaited(refreshFriends());
      unawaited(refreshFriendRequests());
      return;
    }

    if (type == 'friend_removed') {
      unawaited(refreshFriends());
      unawaited(refreshConversations());
      return;
    }

    if (type == 'message' && data is Map) {
      final msg = Message.fromJson(Map<String, dynamic>.from(data));
      final myId = me?.id;
      if (myId == null) return;
      final peerId = msg.fromUserId == myId ? msg.toUserId : msg.fromUserId;
      _appendMessage(peerId, msg);
      if (msg.fromUserId != myId && activePeerId == peerId) {
        unawaited(_markReadInternal(peerId));
      }
      if (msg.fromUserId != myId && activePeerId != peerId) {
        final sender = peers[peerId]?.nickname ?? '新消息';
        unawaited(showLocalNotification(
            sender, _previewOf(msg.kind, msg.content, msg.fileName)));
      }
      unawaited(refreshConversations());
      notifyListeners();
      return;
    }

    if (type == 'group_message' && data is Map) {
      final msg = GroupMessage.fromJson(Map<String, dynamic>.from(data));
      _appendGroupMessage(msg.groupId, msg);
      final myId = me?.id;
      if (myId != null && msg.from.id != myId && activeGroupId == msg.groupId) {
        unawaited(_markGroupReadInternal(msg.groupId));
      }
      if (myId != null && msg.from.id != myId && activeGroupId != msg.groupId) {
        var groupName = '群消息';
        for (final c in conversations) {
          if (c.group?.id == msg.groupId) {
            groupName = c.group!.name;
            break;
          }
        }
        unawaited(showLocalNotification(
            groupName,
            '${msg.from.nickname}: ${_previewOf(msg.kind, msg.content, msg.fileName)}'));
      }
      unawaited(refreshConversations());
      notifyListeners();
      return;
    }

    if (type == 'message_recalled' && data is Map) {
      final id = (data['id'] as num?)?.toInt();
      if (id != null) {
        for (final list in _messages.values) {
          for (final m in list) {
            if (m.id == id) m.isRecalled = true;
          }
        }
        notifyListeners();
        unawaited(refreshConversations());
      }
      return;
    }

    if (type == 'group_message_recalled' && data is Map) {
      final id = (data['id'] as num?)?.toInt();
      final groupId = (data['groupId'] as num?)?.toInt();
      if (id != null && groupId != null) {
        final list = _groupMessages[groupId];
        if (list != null) {
          for (final m in list) {
            if (m.id == id) m.isRecalled = true;
          }
        }
        notifyListeners();
        unawaited(refreshConversations());
      }
      return;
    }

    if (type == 'history_cleared' && data is Map) {
      final peerId = (data['peerId'] as num?)?.toInt();
      if (peerId != null) _applyHistoryCleared(peerId);
      return;
    }

    if (type == 'group_history_cleared' && data is Map) {
      final groupId = (data['groupId'] as num?)?.toInt();
      if (groupId != null) _applyGroupHistoryCleared(groupId);
      return;
    }

    if (type == 'conversation_updated') {
      unawaited(refreshConversations());
      return;
    }

    if (type == 'read' && data is Map) {
      final readerId = (data['readerId'] as num?)?.toInt();
      final list = readerId == null ? null : _messages[readerId];
      if (list != null) {
        for (final m in list) {
          if (m.fromUserId == me?.id) m.isRead = true;
        }
        notifyListeners();
      }
    }
  }

  void _appendMessage(int peerId, Message msg) {
    final list = _messages.putIfAbsent(peerId, () => []);
    if (list.any((m) => m.id == msg.id)) return;
    list.add(msg);
    list.sort((a, b) => a.id.compareTo(b.id));
  }

  void _appendGroupMessage(int groupId, GroupMessage msg) {
    final list = _groupMessages.putIfAbsent(groupId, () => []);
    if (list.any((m) => m.id == msg.id)) return;
    list.add(msg);
    list.sort((a, b) => a.id.compareTo(b.id));
  }

  /// 同一账号在别处登录：本实例被顶下线，清空状态回到登录页。
  Future<void> _handleSessionKicked() async {
    if (me == null) return;
    callController.onLoggedOut();
    await SessionStore.save({});
    await _stopWs();
    api.token = null;
    me = null;
    conversations = [];
    friends = [];
    friendRequests = [];
    _messages.clear();
    _groupMessages.clear();
    _hasMorePrivate.clear();
    _hasMoreGroup.clear();
    peers.clear();
    activePeerId = null;
    activeGroupId = null;
    wsConnected = false;
    lastNotice = '你的账号已在其它地方登录，当前窗口已退出';
    notifyListeners();
  }

  // ---------------- 好友 ----------------

  Future<void> refreshSocial() async {
    await Future.wait([refreshFriends(), refreshFriendRequests()]);
  }

  Future<void> refreshFriends() async {
    if (api.token == null) return;
    try {
      friends = await api.friends();
      notifyListeners();
    } catch (_) {
      // 网络失败时保留旧列表
    }
  }

  Future<void> refreshFriendRequests() async {
    if (api.token == null) return;
    try {
      friendRequests = await api.friendRequests();
      notifyListeners();
    } catch (_) {
      // 网络失败时保留旧列表
    }
  }

  /// 发送好友申请，返回 "pending" 或 "accepted"（对方已申请过我，直接成为好友）。
  Future<String> sendFriendRequest(int toUserId) async {
    final status = await api.sendFriendRequest(toUserId);
    if (status == 'accepted') {
      await refreshSocial();
    }
    return status;
  }

  Future<void> acceptFriendRequest(int requestId) async {
    await api.acceptFriendRequest(requestId);
    await refreshSocial();
  }

  Future<void> rejectFriendRequest(int requestId) async {
    await api.rejectFriendRequest(requestId);
    await refreshFriendRequests();
  }

  Future<void> removeFriend(int userId) async {
    await api.deleteFriend(userId);
    await refreshFriends();
    await refreshConversations();
  }

  // ---------------- 会话与消息 ----------------

  Future<void> refreshConversations() async {
    if (api.token == null) return;
    try {
      conversations = await api.conversations();
      for (final c in conversations) {
        final p = c.peer;
        if (p != null) peers[p.id] = p;
      }
      notifyListeners();
    } catch (_) {
      // 网络失败时保留旧列表
    }
  }

  Future<void> openChat(User peer) async {
    peers[peer.id] = peer;
    activePeerId = peer.id;
    _messages.putIfAbsent(peer.id, () => []);
    notifyListeners();
    try {
      final list = await api.messages(peer.id);
      _hasMorePrivate[peer.id] = list.length >= 50;
      final merged = <int, Message>{
        for (final m in list) m.id: m,
        for (final m in (_messages[peer.id] ?? const <Message>[])) m.id: m,
      };
      final sorted = merged.values.toList()..sort((a, b) => a.id.compareTo(b.id));
      _messages[peer.id] = sorted;
      notifyListeners();
    } catch (_) {
      // 加载历史失败时保留已有内容
    }
    await markRead(peer.id);
    unawaited(refreshConversations());
  }

  /// 加载更早的单聊历史消息（点「加载更早的消息」时调用）。
  Future<void> loadMoreMessages(int peerId) async {
    final existing = _messages[peerId] ?? const <Message>[];
    if (existing.isEmpty) return;
    final list = await api.messages(peerId, beforeId: existing.first.id);
    _hasMorePrivate[peerId] = list.length >= 50;
    final merged = <int, Message>{
      for (final m in list) m.id: m,
      for (final m in existing) m.id: m,
    };
    _messages[peerId] = merged.values.toList()..sort((a, b) => a.id.compareTo(b.id));
    notifyListeners();
  }

  void closeChat(int peerId) {
    if (activePeerId == peerId) activePeerId = null;
  }

  Future<void> markRead(int peerId) async {
    try {
      await _markReadInternal(peerId);
    } catch (_) {
      // 标记已读失败不打断界面
    }
  }

  Future<void> _markReadInternal(int peerId) async {
    final idx = conversations.indexWhere((c) => !c.isGroup && c.peer?.id == peerId);
    if (idx >= 0 && conversations[idx].unread > 0) {
      conversations[idx] = conversations[idx].copyWith(unread: 0);
      notifyListeners();
    }
    await api.markRead(peerId);
  }

  Future<void> _markGroupReadInternal(int groupId) async {
    final idx = conversations.indexWhere((c) => c.group?.id == groupId);
    if (idx >= 0 && conversations[idx].unread > 0) {
      conversations[idx] = conversations[idx].copyWith(unread: 0);
      notifyListeners();
    }
    await api.markGroupRead(groupId);
  }

  /// 把会话标为已读（失败时抛出异常，供菜单操作提示用）。
  Future<void> markConversationRead(Conversation c) async {
    if (c.isGroup) {
      await _markGroupReadInternal(c.group!.id);
    } else {
      await _markReadInternal(c.peer!.id);
    }
  }

  /// 置顶 / 取消置顶会话。
  Future<void> setPinned(Conversation c, bool pinned) async {
    if (c.isGroup) {
      await api.setGroupPinned(c.group!.id, pinned);
    } else {
      await api.setPinned(c.peer!.id, pinned);
    }
    conversations = conversations
        .map((x) => x.isSame(c) ? x.copyWith(pinned: pinned) : x)
        .toList();
    _sortConversations();
    notifyListeners();
    unawaited(refreshConversations());
  }

  /// 把会话标为未读（只影响自己的未读标记，不改变消息本身的已读状态）。
  Future<void> markConversationUnread(Conversation c) async {
    if (c.isGroup) {
      await api.markGroupUnread(c.group!.id);
    } else {
      await api.markConversationUnread(c.peer!.id);
    }
    conversations = conversations.map((x) {
      if (!x.isSame(c)) return x;
      return x.unread > 0 ? x : x.copyWith(unread: 1);
    }).toList();
    notifyListeners();
    unawaited(refreshConversations());
  }

  /// 不显示该聊天：从会话列表隐藏，聊天记录仍保留，有新消息时会重新出现。
  Future<void> hideConversation(Conversation c) async {
    if (c.isGroup) {
      await api.hideGroup(c.group!.id);
    } else {
      await api.hideConversation(c.peer!.id);
    }
    conversations = conversations.where((x) => !x.isSame(c)).toList();
    notifyListeners();
  }

  /// 消息免打扰：开启后该会话不显示红点、不计入未读总数。
  Future<void> muteConversation(Conversation c, bool muted) async {
    if (c.isGroup) {
      await api.muteGroup(c.group!.id, muted);
    } else {
      await api.muteConversation(c.peer!.id, muted);
    }
    conversations = conversations
        .map((x) => x.isSame(c) ? x.copyWith(muted: muted) : x)
        .toList();
    notifyListeners();
  }

  void _sortConversations() {
    conversations.sort((a, b) {
      if (a.pinned != b.pinned) return a.pinned ? -1 : 1;
      final cmp = b.lastMessage.createdAt.compareTo(a.lastMessage.createdAt);
      return cmp != 0 ? cmp : b.lastMessage.id.compareTo(a.lastMessage.id);
    });
  }

  Future<void> sendMessage(int peerId, String content,
      {String kind = 'text', int fileId = 0, int replyToId = 0, int duration = 0}) async {
    try {
      final msg = await api.sendMessage(peerId, content,
          kind: kind, fileId: fileId, replyToId: replyToId, duration: duration);
      _appendMessage(peerId, msg);
      notifyListeners();
      unawaited(refreshConversations());
    } on ApiException catch (e) {
      if (e.status == 0) {
        // 网络异常：放进待重发队列，恢复连接后自动发送
        _pending.add(_PendingSend(
          isGroup: false,
          targetId: peerId,
          content: content,
          kind: kind,
          fileId: fileId,
          replyToId: replyToId,
          duration: duration,
        ));
        _startPendingTimer();
        notifyListeners();
        return;
      }
      rethrow;
    }
  }

  /// 转发消息给某个好友。
  Future<void> forwardToUser(int toUserId, String kind, String content, int fileId) async {
    final msg = await api.sendMessage(toUserId, content, kind: kind, fileId: fileId);
    _appendMessage(toUserId, msg);
    notifyListeners();
    unawaited(refreshConversations());
  }

  /// 撤回自己发的单聊消息（2 分钟内）。
  Future<void> recallPrivateMessage(int peerId, int messageId) async {
    await api.recallMessage(messageId);
    final list = _messages[peerId];
    if (list != null) {
      for (final m in list) {
        if (m.id == messageId) m.isRecalled = true;
      }
    }
    notifyListeners();
    unawaited(refreshConversations());
  }

  /// 清空与某人的聊天记录（只清自己这一侧，不影响对方）。
  Future<void> clearChatHistory(int peerId) async {
    await api.clearHistory(peerId);
    _applyHistoryCleared(peerId);
  }

  void _applyHistoryCleared(int peerId) {
    _messages.remove(peerId);
    conversations = conversations
        .where((c) => c.isGroup || c.peer?.id != peerId)
        .toList();
    notifyListeners();
  }

  void _applyGroupHistoryCleared(int groupId) {
    _groupMessages.remove(groupId);
    conversations = conversations.where((c) => c.group?.id != groupId).toList();
    notifyListeners();
  }

  /// 清空群聊记录（只清自己这一侧）。
  Future<void> clearGroupHistory(int groupId) async {
    await api.clearGroupHistory(groupId);
    _applyGroupHistoryCleared(groupId);
  }

  /// 清空某个会话的聊天记录（单聊 / 群聊）。
  Future<void> clearConversationHistory(Conversation c) async {
    if (c.isGroup) {
      await clearGroupHistory(c.group!.id);
    } else {
      await clearChatHistory(c.peer!.id);
    }
  }

  Future<List<User>> searchUsers(String q) => api.searchUsers(q);

  // ---------------- 群聊 ----------------

  Future<Group> createGroup(String name, List<int> memberIds) async {
    final g = await api.createGroup(name, memberIds);
    unawaited(refreshConversations());
    return g;
  }

  Future<GroupDetail> fetchGroupDetail(int groupId) => api.groupDetail(groupId);

  Future<List<Group>> fetchMyGroups() => api.myGroups();

  Future<Group> renameGroup(int groupId, String name) async {
    final g = await api.renameGroup(groupId, name);
    unawaited(refreshConversations());
    return g;
  }

  Future<Group> updateGroupAvatar(int groupId, List<int> bytes, String contentType) async {
    final g = await api.uploadGroupAvatar(groupId, bytes, contentType);
    unawaited(refreshConversations());
    return g;
  }

  Future<Group> removeGroupAvatar(int groupId) async {
    final g = await api.deleteGroupAvatar(groupId);
    unawaited(refreshConversations());
    return g;
  }

  Future<Group> transferGroupOwner(int groupId, int userId) async {
    final g = await api.transferGroupOwner(groupId, userId);
    unawaited(refreshConversations());
    return g;
  }

  Future<void> disbandGroup(int groupId) async {
    await api.disbandGroup(groupId);
    _applyGroupHistoryCleared(groupId);
  }

  Future<Group> addGroupMembers(int groupId, List<int> userIds) async {
    final g = await api.addGroupMembers(groupId, userIds);
    unawaited(refreshConversations());
    return g;
  }

  Future<void> removeGroupMember(int groupId, int userId) async {
    await api.removeGroupMember(groupId, userId);
    unawaited(refreshConversations());
  }

  Future<Group> updateGroupNotice(int groupId, String notice) async {
    final g = await api.updateGroupNotice(groupId, notice);
    unawaited(refreshConversations());
    return g;
  }

  Future<void> openGroupChat(Group group) async {
    activeGroupId = group.id;
    _groupMessages.putIfAbsent(group.id, () => []);
    notifyListeners();
    try {
      final list = await api.groupMessages(group.id);
      _hasMoreGroup[group.id] = list.length >= 50;
      final merged = <int, GroupMessage>{
        for (final m in list) m.id: m,
        for (final m in (_groupMessages[group.id] ?? const <GroupMessage>[])) m.id: m,
      };
      final sorted = merged.values.toList()..sort((a, b) => a.id.compareTo(b.id));
      _groupMessages[group.id] = sorted;
      notifyListeners();
    } catch (_) {
      // 加载历史失败时保留已有内容
    }
    await markGroupRead(group.id);
    unawaited(refreshConversations());
  }

  /// 加载更早的群历史消息。
  Future<void> loadMoreGroupMessages(int groupId) async {
    final existing = _groupMessages[groupId] ?? const <GroupMessage>[];
    if (existing.isEmpty) return;
    final list = await api.groupMessages(groupId, beforeId: existing.first.id);
    _hasMoreGroup[groupId] = list.length >= 50;
    final merged = <int, GroupMessage>{
      for (final m in list) m.id: m,
      for (final m in existing) m.id: m,
    };
    _groupMessages[groupId] = merged.values.toList()
      ..sort((a, b) => a.id.compareTo(b.id));
    notifyListeners();
  }

  void closeGroupChat(int groupId) {
    if (activeGroupId == groupId) activeGroupId = null;
  }

  Future<void> markGroupRead(int groupId) async {
    try {
      await _markGroupReadInternal(groupId);
    } catch (_) {
      // 标记已读失败不打断界面
    }
  }

  Future<void> sendGroupMessage(int groupId, String content,
      {String kind = 'text', int fileId = 0, int replyToId = 0, int duration = 0}) async {
    try {
      final msg = await api.sendGroupMessage(groupId, content,
          kind: kind, fileId: fileId, replyToId: replyToId, duration: duration);
      _appendGroupMessage(groupId, msg);
      notifyListeners();
      unawaited(refreshConversations());
    } on ApiException catch (e) {
      if (e.status == 0) {
        _pending.add(_PendingSend(
          isGroup: true,
          targetId: groupId,
          content: content,
          kind: kind,
          fileId: fileId,
          replyToId: replyToId,
          duration: duration,
        ));
        _startPendingTimer();
        notifyListeners();
        return;
      }
      rethrow;
    }
  }

  /// 转发消息给某个群。
  Future<void> forwardToGroup(int groupId, String kind, String content, int fileId) async {
    final msg = await api.sendGroupMessage(groupId, content, kind: kind, fileId: fileId);
    _appendGroupMessage(groupId, msg);
    notifyListeners();
    unawaited(refreshConversations());
  }

  /// 撤回自己发的群消息（2 分钟内）。
  Future<void> recallGroupMessage(int groupId, int messageId) async {
    await api.recallGroupMessage(groupId, messageId);
    final list = _groupMessages[groupId];
    if (list != null) {
      for (final m in list) {
        if (m.id == messageId) m.isRecalled = true;
      }
    }
    notifyListeners();
    unawaited(refreshConversations());
  }

  // ---------------- 个人设置 ----------------

  Future<void> updateNickname(String nickname) async {
    final updated = await api.updateNickname(nickname);
    me = updated;
    notifyListeners();
  }

  Future<void> updateBaozaifanId(String baozaifanId) async {
    final updated = await api.updateBaozaifanId(baozaifanId);
    me = updated;
    notifyListeners();
  }

  Future<void> changePassword(String oldPassword, String newPassword) async {
    await api.changePassword(oldPassword, newPassword);
  }

  Future<void> updateAvatar(List<int> bytes, String contentType) async {
    final updated = await api.uploadAvatar(bytes, contentType);
    me = updated;
    notifyListeners();
  }

  Future<void> removeAvatar() async {
    final updated = await api.deleteAvatar();
    me = updated;
    notifyListeners();
  }
}

class _PendingSend {
  final bool isGroup;
  final int targetId;
  final String content;
  final String kind;
  final int fileId;
  final int replyToId;
  final int duration;

  const _PendingSend({
    required this.isGroup,
    required this.targetId,
    required this.content,
    required this.kind,
    required this.fileId,
    required this.replyToId,
    required this.duration,
  });
}

final AppState appState = AppState();
