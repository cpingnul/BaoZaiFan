import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../api.dart';
import '../app_state.dart';
import '../models.dart';
import '../utils/format.dart';
import '../widgets/group_avatar.dart';
import '../widgets/user_avatar.dart';
import 'chat_page.dart';
import 'create_group_page.dart';
import 'friend_profile_page.dart';
import 'friend_requests_page.dart';
import 'group_chat_page.dart';
import 'me_page.dart';

class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  int _tab = 0;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      appState.refreshConversations();
      appState.refreshSocial();
    });
    _timer = Timer.periodic(const Duration(seconds: 15), (_) {
      if (mounted && appState.loggedIn) {
        appState.refreshConversations();
        appState.refreshFriendRequests();
      }
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _openChat(User peer) async {
    await Navigator.of(context)
        .push(MaterialPageRoute(builder: (_) => ChatPage(peer: peer)));
    if (mounted) appState.refreshConversations();
  }

  Future<void> _openGroupChat(Group group) async {
    await Navigator.of(context)
        .push(MaterialPageRoute(builder: (_) => GroupChatPage(group: group)));
    if (mounted) appState.refreshConversations();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: appState,
      builder: (context, _) {
        final unread = appState.totalUnread;
        final badgeText = unread > 99 ? '99+' : '$unread';
        final pending = appState.pendingFriendRequests;
        final pendingBadge = pending > 99 ? '99+' : '$pending';
        return Scaffold(
          appBar: AppBar(
            centerTitle: true,
            titleSpacing: 16,
            title: switch (_tab) {
              0 => Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(
                    Icons.chat_bubble_rounded,
                    color: Color(0xFF0067C0),
                    size: 24,
                  ),
                  const SizedBox(width: 8),
                  Text(
                    '煲仔饭(${appState.conversations.length})',
                    style: const TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
              1 => const Text(
                '通讯录',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
              ),
              _ => const Text(
                '我',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
              ),
            },
            actions: [
              Tooltip(
                message: appState.wsConnected ? '实时连接正常' : '实时连接中断，重连中…',
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: Icon(
                    Icons.circle,
                    size: 10,
                    color: appState.wsConnected
                        ? const Color(0xFF107C10)
                        : Colors.orange,
                  ),
                ),
              ),
              IconButton(
                tooltip: '刷新',
                icon: const Icon(Icons.refresh),
                onPressed: () {
                  appState.refreshConversations();
                  appState.refreshSocial();
                },
              ),
            ],
          ),
          body: IndexedStack(
            index: _tab,
            children: [
              _ConversationsTab(
                onOpenChat: _openChat,
                onOpenGroupChat: _openGroupChat,
              ),
              _ContactsTab(onOpenChat: _openChat),
              const MeTab(),
            ],
          ),
          bottomNavigationBar: NavigationBar(
            selectedIndex: _tab,
            onDestinationSelected: (i) {
              setState(() => _tab = i);
              if (i == 1) appState.refreshSocial();
            },
            destinations: [
              NavigationDestination(
                icon: Badge(
                  isLabelVisible: unread > 0,
                  label: Text(badgeText),
                  child: const Icon(Icons.chat_bubble_outline),
                ),
                selectedIcon: Badge(
                  isLabelVisible: unread > 0,
                  label: Text(badgeText),
                  child: const Icon(Icons.chat_bubble),
                ),
                label: '会话',
              ),
              NavigationDestination(
                icon: Badge(
                  isLabelVisible: pending > 0,
                  label: Text(pendingBadge),
                  child: const Icon(Icons.people_outline),
                ),
                selectedIcon: Badge(
                  isLabelVisible: pending > 0,
                  label: Text(pendingBadge),
                  child: const Icon(Icons.people),
                ),
                label: '通讯录',
              ),
              const NavigationDestination(
                icon: Icon(Icons.person_outline),
                selectedIcon: Icon(Icons.person),
                label: '我',
              ),
            ],
          ),
        );
      },
    );
  }
}

class _ConversationsTab extends StatelessWidget {
  const _ConversationsTab({
    required this.onOpenChat,
    required this.onOpenGroupChat,
  });

  final Future<void> Function(User) onOpenChat;
  final Future<void> Function(Group) onOpenGroupChat;

  static String _preview(Message m) {
    if (m.isRecalled) return '撤回了一条消息';
    if (m.kind == 'image') return '[图片]';
    if (m.kind == 'file') return '[文件] ${m.fileName}';
    if (m.kind == 'voice') return '[语音]';
    if (m.kind == 'location') return '[位置]';
    return m.content.replaceAll('\n', ' ');
  }

  /// 弹确认框并清空聊天记录，返回是否已删除成功。
  Future<bool> _confirmDelete(BuildContext context, Conversation c) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('删除该聊天'),
        content: Text(
          c.isGroup
              ? '确定清空群聊「${c.title}」的聊天记录吗？\n仅清空你这一侧，不影响其他成员。'
              : '确定清空与「${c.title}」的聊天记录吗？\n仅清空你这一侧，不影响对方。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: FilledButton.styleFrom(
              backgroundColor: const Color(0xFFC42B1C),
            ),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (ok != true || !context.mounted) return false;
    try {
      await appState.clearConversationHistory(c);
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('聊天记录已清空')));
      }
      return true;
    } on ApiException catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(e.message)));
      }
    } catch (_) {
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('操作失败，请重试')));
      }
    }
    return false;
  }

  static void _snack(BuildContext context, String text) {
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  static PopupMenuItem<String> _menuItem(
    String value,
    IconData icon,
    String label, {
    Color? color,
  }) {
    final c = color ?? Colors.black87;
    return PopupMenuItem<String>(
      value: value,
      height: 40,
      padding: const EdgeInsets.symmetric(horizontal: 14),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 18, color: c),
          const SizedBox(width: 10),
          Text(label, style: TextStyle(fontSize: 14, color: c)),
        ],
      ),
    );
  }

  /// 长按会话时在手指位置弹出小菜单：标为未读 / 置顶 / 免打扰 / 不显示 / 删除。
  Future<void> _showConversationMenu(
    BuildContext context,
    Conversation c,
    Offset globalPosition,
  ) async {
    final name = c.title;
    final overlay = Overlay.of(context).context.findRenderObject() as RenderBox;
    final local = overlay.globalToLocal(globalPosition);
    final position = RelativeRect.fromRect(
      Rect.fromLTWH(local.dx, local.dy, 0, 0),
      Offset.zero & overlay.size,
    );
    final action = await showMenu<String>(
      context: context,
      position: position,
      items: [
        _menuItem(
          'unread',
          c.unread > 0
              ? Icons.mark_email_read_outlined
              : Icons.mark_email_unread_outlined,
          c.unread > 0 ? '标为已读' : '标为未读',
        ),
        _menuItem(
          'pin',
          c.pinned ? Icons.push_pin : Icons.push_pin_outlined,
          c.pinned ? '取消置顶' : '置顶聊天',
        ),
        _menuItem(
          'mute',
          c.muted
              ? Icons.notifications_outlined
              : Icons.notifications_off_outlined,
          c.muted ? '取消免打扰' : '消息免打扰',
        ),
        _menuItem('hide', Icons.visibility_off_outlined, '不显示该聊天'),
        _menuItem(
          'delete',
          Icons.delete_outline,
          '删除该聊天',
          color: const Color(0xFFC42B1C),
        ),
      ],
    );
    if (action == null || !context.mounted) return;
    try {
      switch (action) {
        case 'pin':
          await appState.setPinned(c, !c.pinned);
          if (context.mounted) {
            _snack(context, c.pinned ? '已取消置顶' : '已置顶「$name」');
          }
        case 'mute':
          await appState.muteConversation(c, !c.muted);
          if (context.mounted) {
            _snack(context, c.muted ? '已取消消息免打扰' : '已开启消息免打扰');
          }
        case 'unread':
          if (c.unread > 0) {
            await appState.markConversationRead(c);
            if (context.mounted) _snack(context, '已标为已读');
          } else {
            await appState.markConversationUnread(c);
            if (context.mounted) _snack(context, '已标为未读');
          }
        case 'hide':
          await appState.hideConversation(c);
          if (context.mounted) {
            _snack(context, '已隐藏「$name」，聊天记录仍保留，有新消息时会重新出现');
          }
        case 'delete':
          await _confirmDelete(context, c);
      }
    } on ApiException catch (e) {
      if (context.mounted) _snack(context, e.message);
    } catch (_) {
      if (context.mounted) _snack(context, '操作失败，请重试');
    }
  }

  @override
  Widget build(BuildContext context) {
    final list = appState.conversations;
    if (list.isEmpty) {
      return RefreshIndicator(
        onRefresh: appState.refreshConversations,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          children: const [
            SizedBox(height: 150),
            Icon(Icons.forum_outlined, size: 56, color: Colors.grey),
            SizedBox(height: 12),
            Center(
              child: Text(
                '还没有会话\n去「通讯录」添加好友后开始聊天吧',
                textAlign: TextAlign.center,
                style: TextStyle(color: Colors.grey, height: 1.6),
              ),
            ),
          ],
        ),
      );
    }

    return RefreshIndicator(
      onRefresh: appState.refreshConversations,
      child: ListView.separated(
        physics: const AlwaysScrollableScrollPhysics(),
        itemCount: list.length,
        separatorBuilder: (_, _) => const Divider(height: 1, indent: 72),
        itemBuilder: (context, i) {
          final c = list[i];
          final mine = c.lastMessage.kind != 'system' &&
              c.lastMessage.fromUserId == appState.me?.id;
          return Container(
            key: ValueKey(
              c.isGroup ? 'group-${c.group!.id}' : 'conversation-${c.peer!.id}',
            ),
            // 置顶的会话用稍深的底色区分
            color: c.pinned ? const Color(0xFFE4E4E4) : null,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onLongPressStart: (d) =>
                  _showConversationMenu(context, c, d.globalPosition),
              child: ListTile(
                leading: c.isGroup
                    ? GroupAvatar(group: c.group!)
                    : UserAvatar(user: c.peer!),
                title: Row(
                  children: [
                    if (c.pinned)
                      const Padding(
                        padding: EdgeInsets.only(right: 4),
                        child: Icon(
                          Icons.push_pin,
                          size: 13,
                          color: Colors.grey,
                        ),
                      ),
                    Expanded(
                      child: Text(
                        c.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ),
                  ],
                ),
                subtitle: Text(
                  '${mine ? '我: ' : ''}${_preview(c.lastMessage)}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: Colors.grey, fontSize: 13),
                ),
                trailing: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (c.muted)
                          const Padding(
                            padding: EdgeInsets.only(right: 3),
                            child: Icon(
                              Icons.notifications_off_outlined,
                              size: 12,
                              color: Colors.grey,
                            ),
                          ),
                        Text(
                          formatChatTime(c.lastMessage.createdAt),
                          style: const TextStyle(
                              fontSize: 11, color: Colors.grey),
                        ),
                      ],
                    ),
                    const SizedBox(height: 5),
                    c.unread > 0 && !c.muted
                        ? Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 1,
                            ),
                            constraints: const BoxConstraints(minWidth: 18),
                            decoration: BoxDecoration(
                              color: const Color(0xFFC42B1C),
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Text(
                              c.unread > 99 ? '99+' : '${c.unread}',
                              textAlign: TextAlign.center,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          )
                        : const SizedBox(height: 18),
                  ],
                ),
                onTap: () => c.isGroup
                    ? onOpenGroupChat(c.group!)
                    : onOpenChat(c.peer!),
              ),
            ),
          );
        },
      ),
    );
  }
}

class _ContactsTab extends StatefulWidget {
  const _ContactsTab({required this.onOpenChat});

  final Future<void> Function(User) onOpenChat;

  @override
  State<_ContactsTab> createState() => _ContactsTabState();
}

class _ContactsTabState extends State<_ContactsTab> {
  final _qCtrl = TextEditingController();
  List<User> _results = [];
  bool _loading = false;
  bool _searched = false;
  String? _error;
  final Set<int> _busy = {};

  @override
  void dispose() {
    _qCtrl.dispose();
    super.dispose();
  }

  void _resetSearch() {
    setState(() {
      _results = [];
      _loading = false;
      _searched = false;
      _error = null;
    });
  }

  Future<void> _search() async {
    final q = _qCtrl.text.trim();
    if (q.isEmpty) {
      _resetSearch();
      return;
    }
    setState(() {
      _loading = true;
      _searched = true;
      _error = null;
    });
    try {
      final r = await appState.searchUsers(q);
      if (!mounted) return;
      setState(() => _results = r);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _results = [];
        _error = e.toString();
      });
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _refreshSearchQuietly() async {
    final q = _qCtrl.text.trim();
    if (q.isEmpty || !_searched) return;
    try {
      final r = await appState.searchUsers(q);
      if (mounted) setState(() => _results = r);
    } catch (_) {
      // 忽略静默刷新失败
    }
  }

  void _snack(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _addFriend(User u) async {
    if (_busy.contains(u.id)) return;
    setState(() => _busy.add(u.id));
    try {
      final status = await appState.sendFriendRequest(u.id);
      _snack(status == 'accepted' ? '对方之前已申请加你，已自动成为好友' : '好友申请已发送，等待对方同意');
      await _refreshSearchQuietly();
    } on ApiException catch (e) {
      _snack(e.message);
    } catch (_) {
      _snack('操作失败，请重试');
    } finally {
      if (mounted) setState(() => _busy.remove(u.id));
    }
  }

  Future<void> _acceptIncoming(User u) async {
    if (_busy.contains(u.id)) return;
    setState(() => _busy.add(u.id));
    try {
      await appState.refreshFriendRequests();
      final matches = appState.friendRequests
          .where((r) => r.from.id == u.id)
          .toList();
      if (matches.isEmpty) {
        await _refreshSearchQuietly();
        _snack('该好友申请已处理');
        return;
      }
      await appState.acceptFriendRequest(matches.first.id);
      _snack('已添加 ${u.nickname} 为好友');
      await _refreshSearchQuietly();
    } on ApiException catch (e) {
      _snack(e.message);
    } catch (_) {
      _snack('操作失败，请重试');
    } finally {
      if (mounted) setState(() => _busy.remove(u.id));
    }
  }

  Future<void> _removeFriend(User u) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('删除好友'),
        content: Text('确定删除好友「${u.nickname}」吗？删除后不能互相发消息。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: FilledButton.styleFrom(
              backgroundColor: const Color(0xFFC42B1C),
            ),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await appState.removeFriend(u.id);
      _snack('已删除好友 ${u.nickname}');
    } on ApiException catch (e) {
      _snack(e.message);
    } catch (_) {
      _snack('操作失败，请重试');
    }
  }

  @override
  Widget build(BuildContext context) {
    final me = appState.me;
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 12, 12, 4),
          child: Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _qCtrl,
                  textInputAction: TextInputAction.search,
                  onSubmitted: (_) => _search(),
                  onChanged: (v) {
                    if (v.trim().isEmpty &&
                        (_searched || _results.isNotEmpty || _error != null)) {
                      _resetSearch();
                    } else {
                      setState(() {});
                    }
                  },
                  decoration: InputDecoration(
                    hintText: '输入煲仔饭号添加好友',
                    prefixIcon: const Icon(Icons.search),
                    suffixIcon: _qCtrl.text.isEmpty
                        ? null
                        : IconButton(
                            tooltip: '清除',
                            icon: const Icon(
                              Icons.cancel,
                              size: 18,
                              color: Colors.grey,
                            ),
                            onPressed: () {
                              _qCtrl.clear();
                              _resetSearch();
                            },
                          ),
                    isDense: true,
                    filled: true,
                    fillColor: Colors.white,
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 12,
                    ),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(24),
                      borderSide: BorderSide.none,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              FilledButton(
                onPressed: _loading ? null : _search,
                child: const Text('搜索'),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
          child: Row(
            children: [
              const Icon(
                Icons.account_circle_outlined,
                size: 16,
                color: Colors.grey,
              ),
              const SizedBox(width: 6),
              Text(
                '账号：${me?.username ?? ''} · 名字：${me?.nickname ?? ''}',
                style: const TextStyle(color: Colors.grey, fontSize: 12),
              ),
            ],
          ),
        ),
        if (_loading)
          const Padding(
            padding: EdgeInsets.all(24),
            child: CircularProgressIndicator(),
          ),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.all(16),
            child: Text(_error!, style: const TextStyle(color: Colors.red)),
          ),
        Expanded(child: _searched ? _buildSearchResults() : _buildContacts()),
      ],
    );
  }

  Widget _buildSearchResults() {
    if (_loading) return const SizedBox.shrink();
    if (_results.isEmpty) {
      return const Center(
        child: Text('没有找到该煲仔饭号对应的用户',
            style: TextStyle(color: Colors.grey)),
      );
    }
    return ListView.separated(
      itemCount: _results.length,
      separatorBuilder: (_, _) => const Divider(height: 1, indent: 72),
      itemBuilder: (ctx, i) {
        final u = _results[i];
        return ListTile(
          leading: UserAvatar(user: u),
          title: Text(u.nickname, maxLines: 1, overflow: TextOverflow.ellipsis),
          subtitle: Text(
            u.baozaifanId.isEmpty ? '@${u.username}' : '煲仔饭号：${u.baozaifanId}',
          ),
          trailing: _buildRelationAction(u),
        );
      },
    );
  }

  Widget _buildRelationAction(User u) {
    final busy = _busy.contains(u.id);
    switch (u.relation) {
      case 'self':
        return const Text(
          '这是你自己',
          style: TextStyle(color: Colors.grey, fontSize: 13),
        );
      case 'friend':
        return TextButton.icon(
          onPressed: () => widget.onOpenChat(u),
          icon: const Icon(Icons.chat_bubble_outline, size: 18),
          label: const Text('发消息'),
        );
      case 'outgoing':
        return const Text(
          '等待验证',
          style: TextStyle(color: Colors.grey, fontSize: 13),
        );
      case 'incoming':
        return FilledButton(
          onPressed: busy ? null : () => _acceptIncoming(u),
          style: FilledButton.styleFrom(
            backgroundColor: const Color(0xFF0067C0),
            minimumSize: const Size(0, 34),
            padding: const EdgeInsets.symmetric(horizontal: 14),
          ),
          child: const Text('同意'),
        );
      default:
        return FilledButton(
          onPressed: busy ? null : () => _addFriend(u),
          style: FilledButton.styleFrom(
            backgroundColor: const Color(0xFF0067C0),
            minimumSize: const Size(0, 34),
            padding: const EdgeInsets.symmetric(horizontal: 14),
          ),
          child: const Text('添加'),
        );
    }
  }

  Widget _buildContacts() {
    final friends = appState.friends;
    final pending = appState.pendingFriendRequests;
    final pendingText = pending > 99 ? '99+' : '$pending';
    return RefreshIndicator(
      onRefresh: appState.refreshSocial,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        children: [
          ListTile(
            leading: Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                color: const Color(0xFF0067C0),
                borderRadius: BorderRadius.circular(6),
              ),
              child: const Icon(Icons.group_add, color: Colors.white),
            ),
            title: const Text(
              '发起群聊',
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.w500),
            ),
            trailing: const Icon(Icons.chevron_right, color: Colors.grey),
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => const CreateGroupPage()),
            ),
          ),
          const Divider(height: 1),
          ListTile(
            leading: Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                color: const Color(0xFFFA9D3B),
                borderRadius: BorderRadius.circular(6),
              ),
              child: const Icon(Icons.person_add_alt_1, color: Colors.white),
            ),
            title: const Text(
              '新的朋友',
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.w500),
            ),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (pending > 0)
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 1,
                    ),
                    constraints: const BoxConstraints(minWidth: 18),
                    decoration: BoxDecoration(
                      color: const Color(0xFFC42B1C),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Text(
                      pendingText,
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                const SizedBox(width: 4),
                const Icon(Icons.chevron_right, color: Colors.grey),
              ],
            ),
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => const FriendRequestsPage()),
            ),
          ),
          const Divider(height: 1),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 6),
            child: Text(
              '我的好友（${friends.length}）',
              style: const TextStyle(color: Colors.grey, fontSize: 12),
            ),
          ),
          if (friends.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 24, vertical: 32),
              child: Text(
                '还没有好友\n在上方输入对方的煲仔饭号发送好友申请，对方同意后即可聊天',
                textAlign: TextAlign.center,
                style: TextStyle(color: Colors.grey, height: 1.6),
              ),
            )
          else
            ...friends.map(
              (f) => ListTile(
                key: ValueKey('friend-${f.id}'),
                leading: UserAvatar(user: f),
                title: Text(
                  f.nickname,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                subtitle: Text(
                  f.baozaifanId.isEmpty ? '@${f.username}' : '煲仔饭号：${f.baozaifanId}',
                ),
                trailing: PopupMenuButton<String>(
                  tooltip: '更多',
                  onSelected: (v) {
                    if (v == 'delete') _removeFriend(f);
                  },
                  itemBuilder: (_) => const [
                    PopupMenuItem(value: 'delete', child: Text('删除好友')),
                  ],
                ),
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute(
                      builder: (_) => FriendProfilePage(user: f)),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
