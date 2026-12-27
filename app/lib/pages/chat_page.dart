import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../api.dart';
import '../app_state.dart';
import '../call_controller.dart';
import '../models.dart';
import '../utils/format.dart';
import '../widgets/chat_input_bar.dart';
import '../widgets/fluent_menu.dart';
import '../widgets/message_bubble.dart';
import '../widgets/user_avatar.dart';
import 'forward_page.dart';

class ChatPage extends StatefulWidget {
  const ChatPage({super.key, required this.peer});

  final User peer;

  @override
  State<ChatPage> createState() => _ChatPageState();
}

class _ChatPageState extends State<ChatPage> {
  final _scrollCtrl = ScrollController();
  bool _loading = true;
  int _replyToId = 0;
  String? _replyName;
  String? _replyPreview;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      await appState.openChat(widget.peer);
      if (mounted) setState(() => _loading = false);
      unawaited(appState.refreshFriends());
    });
  }

  @override
  void dispose() {
    appState.closeChat(widget.peer.id);
    _scrollCtrl.dispose();
    super.dispose();
  }

  void _snack(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _sendText(String text, int replyToId) async {
    await appState.sendMessage(widget.peer.id, text, replyToId: replyToId);
    if (mounted) {
      setState(() {
        _replyToId = 0;
        _replyName = null;
        _replyPreview = null;
      });
    }
  }

  Future<void> _sendAttachment(int fileId, String kind) async {
    await appState.sendMessage(widget.peer.id, '', kind: kind, fileId: fileId);
  }

  Future<void> _sendVoice(int fileId, int duration) async {
    await appState.sendMessage(widget.peer.id, '',
        kind: 'voice', fileId: fileId, duration: duration);
  }

  Future<void> _sendLocation(String content, int replyToId) async {
    await appState.sendMessage(widget.peer.id, content,
        kind: 'location', replyToId: replyToId);
    if (mounted) {
      setState(() {
        _replyToId = 0;
        _replyName = null;
        _replyPreview = null;
      });
    }
  }

  void _startCall(bool video) {
    final me = appState.me;
    if (me == null) return;
    if (callController.inCall) {
      _snack('当前正在通话中');
      return;
    }
    callController.startCall(widget.peer, video: video, me: me);
  }

  Future<void> _loadMore() async {
    try {
      await appState.loadMoreMessages(widget.peer.id);
    } on ApiException catch (e) {
      _snack(e.message);
    } catch (_) {
      _snack('加载失败，请重试');
    }
  }

  Future<void> _confirmClearHistory() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('清空聊天记录'),
        content: Text('确定清空与「${widget.peer.nickname}」的聊天记录吗？\n仅清空你这一侧，不影响对方。'),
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
      await appState.clearChatHistory(widget.peer.id);
      _snack('聊天记录已清空');
    } on ApiException catch (e) {
      _snack(e.message);
    } catch (_) {
      _snack('操作失败，请重试');
    }
  }

  String _msgPreview(Message msg) {
    if (msg.isRecalled) return '撤回了一条消息';
    if (msg.kind == 'image') return '[图片]';
    if (msg.kind == 'file') return '[文件] ${msg.fileName}';
    if (msg.kind == 'voice') return '[语音]';
    if (msg.kind == 'location') return '[位置]';
    final s = msg.content.replaceAll('\n', ' ').trim();
    return s.length <= 60 ? s : '${s.substring(0, 60)}…';
  }

  Future<void> _showMessageActions(
      Message msg, User sender, Offset globalPosition) async {
    final myId = appState.me?.id;
    final isMine = msg.fromUserId == myId;
    final canRecall = isMine &&
        !msg.isRecalled &&
        DateTime.now().millisecondsSinceEpoch - msg.createdAt <= 2 * 60 * 1000;
    final items = <PopupMenuEntry<String>>[
      if (msg.kind == 'text' && !msg.isRecalled)
        fluentMenuItem('copy', Icons.copy_outlined, '复制'),
      if (!msg.isRecalled) ...[
        fluentMenuItem('reply', Icons.format_quote_outlined, '引用'),
        fluentMenuItem('forward', Icons.forward_outlined, '转发'),
      ],
      if (canRecall)
        fluentMenuItem('recall', Icons.undo, '撤回',
            color: const Color(0xFFC42B1C)),
    ];
    if (items.isEmpty) return;
    final action = await showMenuAt<String>(context, globalPosition, items);
    if (action == null || !mounted) return;
    switch (action) {
      case 'copy':
        await Clipboard.setData(ClipboardData(text: msg.content));
        _snack('已复制');
      case 'reply':
        final name = isMine ? '我' : sender.nickname;
        setState(() {
          _replyToId = msg.id;
          _replyName = name;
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
          await appState.recallPrivateMessage(widget.peer.id, msg.id);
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
              widget.peer.nickname,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
            ),
            Text(
              widget.peer.baozaifanId.isEmpty
                  ? '@${widget.peer.username}'
                  : '煲仔饭号：${widget.peer.baozaifanId}',
              style: const TextStyle(fontSize: 12, color: Colors.grey),
            ),
          ],
        ),
        actions: [
          PopupMenuButton<String>(
            tooltip: '更多',
            onSelected: (v) {
              if (v == 'clear') _confirmClearHistory();
            },
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'clear', child: Text('清空聊天记录')),
            ],
          ),
        ],
      ),
      body: ListenableBuilder(
        listenable: appState,
        builder: (context, _) {
          final messages = appState.messagesFor(widget.peer.id);
          final hasMore = appState.hasMoreMessagesFor(widget.peer.id);
          final isFriend = appState.isFriend(widget.peer.id);
          final me = appState.me;
          final peer = appState.peers[widget.peer.id] ?? widget.peer;
          return Column(
            children: [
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
                              final isMine = msg.fromUserId == me?.id;
                              final sender =
                                  isMine ? (me ?? widget.peer) : peer;
                              return _MessageItem(
                                message: msg,
                                isMine: isMine,
                                showTime: showTime,
                                user: sender,
                                onLongPress: (pos) =>
                                    _showMessageActions(msg, sender, pos),
                              );
                            },
                          ),
              ),
              if (isFriend || _loading)
                ChatInputBar(
                  onSendText: _sendText,
                  onSendAttachment: _sendAttachment,
                  onSendVoice: _sendVoice,
                  onSendLocation: _sendLocation,
                  onStartCall: _startCall,
                  replyToId: _replyToId,
                  replyName: _replyName,
                  replyPreview: _replyPreview,
                  onCancelReply: () => setState(() {
                    _replyToId = 0;
                    _replyName = null;
                    _replyPreview = null;
                  }),
                )
              else
                _buildNotFriendBar(),
            ],
          );
        },
      ),
    );
  }

  Widget _buildNotFriendBar() {
    return Container(
      color: const Color(0xFFF7F7F7),
      child: const SafeArea(
        top: false,
        child: Padding(
          padding: EdgeInsets.fromLTRB(16, 14, 16, 14),
          child: Text(
            '你们还不是好友，请到「通讯录」搜索对方并添加，对方同意后才能聊天',
            textAlign: TextAlign.center,
            style: TextStyle(color: Colors.grey, fontSize: 13),
          ),
        ),
      ),
    );
  }
}

class _MessageItem extends StatelessWidget {
  const _MessageItem({
    required this.message,
    required this.isMine,
    required this.showTime,
    required this.user,
    required this.onLongPress,
  });

  final Message message;
  final bool isMine;
  final bool showTime;

  /// 发送者（用于显示头像）。
  final User user;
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

    if (message.isRecalled) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          timeHeader,
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Text(
              '${isMine ? '你' : user.nickname} 撤回了一条消息',
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 12, color: Colors.grey),
            ),
          ),
        ],
      );
    }

    final avatar = UserAvatar(user: user, radius: 18);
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
        bubble,
        if (isMine)
          Padding(
            padding: const EdgeInsets.only(top: 2, right: 2),
            child: Text(
              message.isRead ? '已读' : '未读',
              style: const TextStyle(fontSize: 10, color: Colors.grey),
            ),
          ),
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
