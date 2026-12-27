import 'package:material_ui/material_ui.dart';

import '../api.dart';
import '../app_state.dart';
import '../models.dart';
import '../widgets/group_avatar.dart';
import '../widgets/user_avatar.dart';

/// 转发目标：好友或群聊。
class ForwardTarget {
  final User? user;
  final Group? group;

  const ForwardTarget.user(this.user) : group = null;

  const ForwardTarget.group(this.group) : user = null;
}

/// 选择转发目标：好友 + 我加入的群。
class ForwardPage extends StatefulWidget {
  const ForwardPage({super.key});

  @override
  State<ForwardPage> createState() => _ForwardPageState();
}

class _ForwardPageState extends State<ForwardPage> {
  List<Group> _groups = [];
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final groups = await appState.fetchMyGroups();
      if (mounted) {
        setState(() {
          _groups = groups;
          _loading = false;
        });
      }
      appState.refreshFriends();
    } on ApiException catch (e) {
      if (mounted) {
        setState(() {
          _error = e.message;
          _loading = false;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _error = '加载失败，请重试';
          _loading = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('转发给')),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
              ? Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(_error!, style: const TextStyle(color: Colors.grey)),
                      TextButton(onPressed: _load, child: const Text('重试')),
                    ],
                  ),
                )
              : ListenableBuilder(
                  listenable: appState,
                  builder: (context, _) {
                    final friends = appState.friends;
                    return ListView(
                      children: [
                        if (friends.isNotEmpty) ...[
                          const Padding(
                            padding: EdgeInsets.fromLTRB(16, 12, 16, 4),
                            child: Text('好友',
                                style: TextStyle(color: Colors.grey, fontSize: 12)),
                          ),
                          ...friends.map((f) => ListTile(
                                leading: UserAvatar(user: f),
                                title: Text(f.nickname,
                                    maxLines: 1, overflow: TextOverflow.ellipsis),
                                onTap: () =>
                                    Navigator.pop(context, ForwardTarget.user(f)),
                              )),
                        ],
                        if (_groups.isNotEmpty) ...[
                          const Padding(
                            padding: EdgeInsets.fromLTRB(16, 12, 16, 4),
                            child: Text('群聊',
                                style: TextStyle(color: Colors.grey, fontSize: 12)),
                          ),
                          ..._groups.map((g) => ListTile(
                                leading: GroupAvatar(group: g),
                                title: Text(g.name,
                                    maxLines: 1, overflow: TextOverflow.ellipsis),
                                subtitle: Text('群聊（${g.memberCount} 人）',
                                    style: const TextStyle(fontSize: 12)),
                                onTap: () =>
                                    Navigator.pop(context, ForwardTarget.group(g)),
                              )),
                        ],
                        if (friends.isEmpty && _groups.isEmpty)
                          const Padding(
                            padding: EdgeInsets.all(40),
                            child: Center(
                              child: Text('没有可以转发的目标',
                                  style: TextStyle(color: Colors.grey)),
                            ),
                          ),
                      ],
                    );
                  },
                ),
    );
  }
}
