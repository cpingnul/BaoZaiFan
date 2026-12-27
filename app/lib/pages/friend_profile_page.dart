import 'package:material_ui/material_ui.dart';

import '../app_state.dart';
import '../call_controller.dart';
import '../models.dart';
import '../widgets/fluent_menu.dart';
import '../widgets/setting_group.dart';
import '../widgets/user_avatar.dart';
import 'chat_page.dart';

/// 好友资料页：显示头像、名字、账号、煲仔饭号，并提供「发消息」「音视频通话」入口。
class FriendProfilePage extends StatelessWidget {
  const FriendProfilePage({super.key, required this.user});

  final User user;

  User _latest() {
    for (final f in appState.friends) {
      if (f.id == user.id) return f;
    }
    return user;
  }

  Future<void> _startCall(BuildContext anchorContext, User u) async {
    final messenger = ScaffoldMessenger.of(anchorContext);
    if (callController.inCall) {
      messenger.showSnackBar(const SnackBar(content: Text('当前正在通话中')));
      return;
    }
    final me = appState.me;
    if (me == null) return;
    final action = await showAnchoredMenu<String>(anchorContext, [
      fluentMenuItem('voice', Icons.call_outlined, '语音通话'),
      fluentMenuItem('video', Icons.videocam_outlined, '视频通话'),
    ]);
    if (action == null) return;
    if (callController.inCall) {
      messenger.showSnackBar(const SnackBar(content: Text('当前正在通话中')));
      return;
    }
    callController.startCall(u, video: action == 'video', me: me);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('好友资料')),
      body: ListenableBuilder(
        listenable: appState,
        builder: (context, _) {
          final u = _latest();
          return ListView(
            padding: const EdgeInsets.fromLTRB(16, 24, 16, 24),
            children: [
              Center(child: UserAvatar(user: u, radius: 48)),
              const SizedBox(height: 14),
              Center(
                child: Text(
                  u.nickname,
                  style: const TextStyle(
                      fontSize: 22, fontWeight: FontWeight.w600),
                ),
              ),
              const SizedBox(height: 6),
              Center(
                child: Text(
                  u.baozaifanId.isEmpty ? '@${u.username}' : '煲仔饭号：${u.baozaifanId}',
                  style: const TextStyle(color: Colors.grey, fontSize: 14),
                ),
              ),
              const SizedBox(height: 28),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: () {
                        Navigator.of(context).push(
                          MaterialPageRoute(
                              builder: (_) => ChatPage(peer: u)),
                        );
                      },
                      icon: const Icon(Icons.chat_bubble_outline, size: 18),
                      label: const Text('发消息'),
                      style: OutlinedButton.styleFrom(
                        minimumSize: const Size(0, 44),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(6),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Builder(
                      builder: (btnCtx) => FilledButton.icon(
                        onPressed: () => _startCall(btnCtx, u),
                        icon: const Icon(Icons.videocam_outlined, size: 18),
                        label: const Text('音视频通话'),
                        style: FilledButton.styleFrom(
                          backgroundColor: const Color(0xFF0067C0),
                          minimumSize: const Size(0, 44),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(6),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 20),
              SettingGroup(
                margin: EdgeInsets.zero,
                children: [
                  ListTile(
                    dense: true,
                    leading: const Icon(Icons.badge_outlined),
                    title: const Text('名字'),
                    trailing: Text(u.nickname,
                        style: const TextStyle(color: Colors.grey)),
                  ),
                  ListTile(
                    dense: true,
                    leading: const Icon(Icons.alternate_email),
                    title: const Text('账号'),
                    trailing: Text(u.username,
                        style: const TextStyle(color: Colors.grey)),
                  ),
                  ListTile(
                    dense: true,
                    leading: const Icon(Icons.tag),
                    title: const Text('煲仔饭号'),
                    trailing: Text(u.baozaifanId.isEmpty ? '-' : u.baozaifanId,
                        style: const TextStyle(color: Colors.grey)),
                  ),
                ],
              ),
            ],
          );
        },
      ),
    );
  }
}
