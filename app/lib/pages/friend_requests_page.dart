import 'package:material_ui/material_ui.dart';

import '../api.dart';
import '../app_state.dart';
import '../models.dart';
import '../widgets/user_avatar.dart';

/// 「新的朋友」：收到的待处理好友申请，可同意或拒绝。
class FriendRequestsPage extends StatelessWidget {
  const FriendRequestsPage({super.key});

  Future<void> _accept(BuildContext context, FriendRequest r) async {
    try {
      await appState.acceptFriendRequest(r.id);
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('已添加 ${r.from.nickname} 为好友')),
        );
      }
    } on ApiException catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.message)));
      }
    } catch (_) {
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('操作失败，请重试')));
      }
    }
  }

  Future<void> _reject(BuildContext context, FriendRequest r) async {
    try {
      await appState.rejectFriendRequest(r.id);
    } on ApiException catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.message)));
      }
    } catch (_) {
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('操作失败，请重试')));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('新的朋友')),
      body: ListenableBuilder(
        listenable: appState,
        builder: (context, _) {
          final list = appState.friendRequests;
          if (list.isEmpty) {
            return const Center(
              child: Text('暂无新的好友申请', style: TextStyle(color: Colors.grey)),
            );
          }
          return RefreshIndicator(
            onRefresh: appState.refreshFriendRequests,
            child: ListView.separated(
              physics: const AlwaysScrollableScrollPhysics(),
              itemCount: list.length,
              separatorBuilder: (_, _) => const Divider(height: 1, indent: 72),
              itemBuilder: (context, i) {
                final r = list[i];
                final handle = r.from.baozaifanId.isEmpty
                    ? '@${r.from.username}'
                    : '煲仔饭号：${r.from.baozaifanId}';
                return ListTile(
                  leading: UserAvatar(user: r.from),
                  title: Text(r.from.nickname,
                      maxLines: 1, overflow: TextOverflow.ellipsis),
                  subtitle: Text(
                    r.message.isEmpty ? handle : '${r.message}（$handle）',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      TextButton(
                        onPressed: () => _reject(context, r),
                        child: const Text('拒绝'),
                      ),
                      const SizedBox(width: 4),
                      FilledButton(
                        onPressed: () => _accept(context, r),
                        style: FilledButton.styleFrom(
                          backgroundColor: const Color(0xFF0067C0),
                          minimumSize: const Size(0, 34),
                          padding: const EdgeInsets.symmetric(horizontal: 14),
                        ),
                        child: const Text('同意'),
                      ),
                    ],
                  ),
                );
              },
            ),
          );
        },
      ),
    );
  }
}
