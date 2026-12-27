import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../api.dart';
import '../app_state.dart';
import '../models.dart';
import '../utils/format.dart';
import '../widgets/chat_input_bar.dart';
import '../widgets/fluent_menu.dart';
import '../widgets/message_bubble.dart';
import '../widgets/user_avatar.dart';
import 'forward_page.dart';
import 'group_info_page.dart';

/// 群聊天窗口：消息带发送者头像 / 名字、顶部群公告、群信息入口。
class GroupChatPage extends StatefulWidget {
  const GroupChatPage({super.key, required this.group});

  final Group group;

  @override
  State<GroupChatPage> createState() => _GroupChatPageState();
}

class _GroupChatPageState extends State<GroupChatPage> {
  final _scrollCtrl = ScrollController();
  late Group _group;
  bool _loading = true;
  int _replyToId = 0;
  String? _replyName;
  String? _replyPreview;

  @override
  void initState() {
    super.initState();
    _group = widget.group;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      await appState.openGroupChat(_group);
      if (mounted) setState(() => _loading = false);
      unawaited(_refreshDetail());
    });
  }

  Future<void> _refreshDetail() async {
    try {
      final d = await appState.fetchGroupDetail(_group.id);
      if (mounted) {
        setState(() => _group = d.group);
      }
    } catch (_) {
      // 保留旧的群资料
    }
  }

  @override
  void dispose() {
    appState.closeGroupChat(_group.id);
    _scrollCtrl.dispose();
    super.dispose();
  }

  void _snack(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _sendText(String text, int replyToId) async {
    await appState.sendGroupMessage(_group.id, text, replyToId: replyToId);
    if (mounted) {
      setState(() {
        _replyToId = 0;
        _replyName = null;
        _replyPreview = null;
      });
    }
  }

  Future<void> _sendAttachment(int fileId, String kind) async {
    await appState.sendGroupMessage(_group.id, '', kind: kind, fileId: fileId);
  }

  Future<void> _sendVoice(int fileId, int duration) async {
    await appState.sendGroupMessage(_group.id, '',
        kind: 'voice', fileId: fileId, duration: duration);
  }

  Future<void> _sendLocation(String content, int replyToId) async {
    await appState.sendGroupMessage(_group.id, content,
        kind: 'location', replyToId: replyToId);
    if (mounted) {
      setState(() {
        _replyToId = 0;
        _replyName = null;
        _replyPreview = null;
      });
    }
  }

  Future<void> _loadMore() async {
    try {
      await appState.loadMoreGroupMessages(_group.id);
    } on ApiException catch (e) {
      _snack(e.message);
    } catch (_) {
      _snack('加载失败，请重试');
    }
  }

  Future<void> _showNotice() async {
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('群公告'),
        content: SingleChildScrollView(
          child: Text(_group.notice.isEmpty ? '暂无群公告' : _group.notice),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('确定'),
          ),
        ],
      ),
    );
  }

  Future<void> _confirmClearHistory() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('清空聊天记录'),
        content: Text('确定清空群聊「${_group.name}」的聊天记录吗？\n仅清空你这一侧，不影响其他成员。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: FilledButton.styleFrom(
                backgroundColor: const Color(0xFFC42B1C)),
            child: const Text('清空'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    try {
      await appState.clearGroupHistory(_group.id);
      _snack('聊天记录已清空');
    } on ApiException catch (e) {
      _snack(e.message);
    } catch (_) {
      _snack('操作失败，请重试');
    }
  }

  Future<void> _openInfo() async {
    await Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => GroupInfoPage(group: _group)),
    );
    if (!mounted) return;
    unawaited(_refreshDetail());
  }

  String _msgPreview(GroupMessage msg) {
    if (msg.isRecalled) return '撤回了一条消息';
    if (msg.kind == 'image') return '[图片]';
    if (msg.kind == 'file') return '[文件] ${msg.fileName}';
    if (msg.kind == 'voice') return '[语音]';
    if (msg.kind == 'location') return '[位置]';
    final s = msg.content.replaceAll('\n', ' ').trim();
    return s.length <= 60 ? s : '${s.substring(0, 60)}…';
  }

  Future<void> _showMessageActions(
      GroupMessage msg, Offset globalPosition) async {
    if (msg.kind == 'system' || msg.isRecalled) return;
    final myId = appState.me?.id;
    final isMine = msg.from.id == myId;
    final canRecall = isMine &&
        DateTime.now().millisecondsSinceEpoch - msg.createdAt <= 2 * 60 * 1000;
    final items = <PopupMenuEntry<String>>[
      if (msg.kind == 'text') fluentMenuItem('copy', Icons.copy_outlined, '复制'),
      fluentMenuItem('reply', Icons.format_quote_outlined, '引用'),
      fluentMenuItem('forward', Icons.forward_outlined, '转发'),
      if (canRecall)
        fluentMenuItem('recall', Icons.undo, '撤回',
            color: const Color(0xFFC42B1C)),
    ];
    final action = await showMenuAt<String>(context, globalPosition, items);
    if (action == null || !mounted) return;
    switch (action) {
      case 'copy':
        await Clipboard.setData(ClipboardData(text: msg.content));
        _snack('已复制');
      case 'reply':
        setState(() {
          _replyToId = msg.id;
          _replyName = isMine ? '我' : msg.from.nickname;
          _replyPreview = _msgPreview(msg);
        });
      case 'forward':
        final target = await Navigator.of(context).push<ForwardTarget>(
          MaterialPageRoute(builder: (_) => const ForwardPage()),
        );
        if (target == null || !mounted) return;
        try {
          if (target.user != null) {
            await appState.forwardToUser(
                target.user!.id, msg.kind, msg.content, msg.fileId);
            _snack('已转发给 ${target.user!.nickname}');
          } else if (target.group != null) {
            await appState.forwardToGroup(
                target.group!.id, msg.kind, msg.content, msg.fileId);
            _snack('已转发到群「${target.group!.name}」');
          }
        } on ApiException catch (e) {
          _snack(e.message);
        } catch (_) {
          _snack('转发失败，请重试');
        }
      case 'recall':
        try {
          await appState.recallGroupMessage(_group.id, msg.id);
          _snack('已撤回');
        } on ApiException catch (e) {
          _snack(e.message);
        } catch (_) {
          _snack('撤回失败，请重试');
        }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              _group.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
            ),
            Text(
              '群聊（${_group.memberCount} 人）',
              style: const TextStyle(fontSize: 12, color: Colors.grey),
            ),
          ],
        ),
        actions: [
          PopupMenuButton<String>(
            tooltip: '更多',
            onSelected: (v) {
              if (v == 'notice') _showNotice();
              if (v == 'members') _openInfo();
              if (v == 'clear') _confirmClearHistory();
            },
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'notice', child: Text('群公告')),
              PopupMenuItem(value: 'members', child: Text('群成员 / 群信息')),
              PopupMenuItem(value: 'clear', child: Text('清空聊天记录')),
            ],
          ),
        ],
      ),
      body: ListenableBuilder(
        listenable: appState,
        builder: (context, _) {
          final messages = appState.groupMessagesFor(_group.id);
          final hasMore = appState.hasMoreGroupMessagesFor(_group.id);
          final myId = appState.me?.id;
          return Column(
            children: [
              if (_group.notice.isNotEmpty)
                InkWell(
                  onTap: _showNotice,
                  child: Container(
                    width: double.infinity,
                    color: const Color(0xFFFFF9E6),
                    padding: const EdgeInsets.symmetric(
                        horizontal: 12, vertical: 8),
                    child: Row(
                      children: [
                        const Icon(Icons.campaign_outlined,
                            size: 16, color: Color(0xFFD48806)),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            '群公告：${_group.notice}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                                fontSize: 12, color: Color(0xFF8C6D1F)),
                          ),
                        ),
                        const Icon(Icons.chevron_right,
                            size: 16, color: Color(0xFFD48806)),
                      ],
                    ),
                  ),
                ),
              Expanded(
                child: _loading && messages.isEmpty
                    ? const Center(child: CircularProgressIndicator())
                    : messages.isEmpty
                        ? const Center(
                            child: Text('还没有消息，打个招呼吧 👋',
                                style: TextStyle(color: Colors.grey)),
                          )
                        : ListView.builder(
                            controller: _scrollCtrl,
                            reverse: true,
                            padding: const EdgeInsets.symmetric(
                                horizontal: 12, vertical: 10),
                            itemCount: messages.length + (hasMore ? 1 : 0),
                            itemBuilder: (context, index) {
                              if (hasMore && index == messages.length) {
                                return Center(
                                  child: TextButton(
                                    onPressed: _loadMore,
                                    child: const Text('加载更早的消息'),
                                  ),
                                );
                              }
                              final i = messages.length - 1 - index;
                              final msg = messages[i];
                              final prev = i > 0 ? messages[i - 1] : null;
                              final showTime = prev == null ||
                                  msg.createdAt - prev.createdAt > 5 * 60 * 1000;
                              return _GroupMessageItem(
                                message: msg,
                                isMine: msg.from.id == myId,
                                showTime: showTime,
                                onLongPress: (pos) =>
                                    _showMessageActions(msg, pos),
                              );
                            },
                          ),
              ),
              ChatInputBar(
                onSendText: _sendText,
                onSendAttachment: _sendAttachment,
                onSendVoice: _sendVoice,
                onSendLocation: _sendLocation,
                replyToId: _replyToId,
                replyName: _replyName,
                replyPreview: _replyPreview,
                onCancelReply: () => setState(() {
                  _replyToId = 0;
                  _replyName = null;
                  _replyPreview = null;
                }),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _GroupMessageItem extends StatelessWidget {
  const _GroupMessageItem({
    required this.message,
    required this.isMine,
    required this.showTime,
    required this.onLongPress,
  });

  final GroupMessage message;
  final bool isMine;
  final bool showTime;
  final void Function(Offset globalPosition) onLongPress;

  @override
  Widget build(BuildContext context) {
    final timeHeader = showTime
        ? Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Text(
              formatChatTime(message.createdAt),
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 11, color: Colors.grey),
            ),
          )
        : const SizedBox.shrink();

    if (message.kind == 'system') {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          timeHeader,
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Text(
              message.content,
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 12, color: Colors.grey),
            ),
          ),
        ],
      );
    }

    if (message.isRecalled) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          timeHeader,
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Text(
              '${isMine ? '你' : message.from.nickname} 撤回了一条消息',
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 12, color: Colors.grey),
            ),
          ),
        ],
      );
    }

    final avatar = UserAvatar(user: message.from, radius: 18);
    final bubble = MessageBubble(
      kind: message.kind,
      content: message.content,
      fileId: message.fileId,
      fileName: message.fileName,
      fileSize: message.fileSize,
      replyPreview: message.replyPreview,
      isMine: isMine,
      duration: message.duration,
    );
    final bubbleColumn = Column(
      crossAxisAlignment:
          isMine ? CrossAxisAlignment.end : CrossAxisAlignment.start,
      children: [
        if (!isMine)
          Padding(
            padding: const EdgeInsets.only(left: 2, bottom: 3),
            child: Text(
              message.from.nickname,
              style: const TextStyle(fontSize: 11, color: Colors.grey),
            ),
          ),
        bubble,
      ],
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        timeHeader,
        GestureDetector(
          behavior: HitTestBehavior.opaque,
          onLongPressStart: (d) => onLongPress(d.globalPosition),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 3),
            child: Row(
              mainAxisAlignment:
                  isMine ? MainAxisAlignment.end : MainAxisAlignment.start,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: isMine
                  ? [
                      Flexible(child: bubbleColumn),
                      const SizedBox(width: 8),
                      avatar,
                    ]
                  : [
                      avatar,
                      const SizedBox(width: 8),
                      Flexible(child: bubbleColumn),
                    ],
            ),
          ),
        ),
      ],
    );
  }
}
