import 'package:material_ui/material_ui.dart';

import '../api.dart';
import '../app_state.dart';
import '../widgets/user_avatar.dart';
import 'group_chat_page.dart';

/// 发起群聊：从好友里多选成员，可填群名称。
class CreateGroupPage extends StatefulWidget {
  const CreateGroupPage({super.key});

  @override
  State<CreateGroupPage> createState() => _CreateGroupPageState();
}

class _CreateGroupPageState extends State<CreateGroupPage> {
  final _nameCtrl = TextEditingController();
  final Set<int> _selected = {};
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      appState.refreshFriends();
    });
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    super.dispose();
  }

  Future<void> _create() async {
    if (_busy || _selected.isEmpty) return;
    setState(() => _busy = true);
    try {
      final g = await appState.createGroup(_nameCtrl.text.trim(), _selected.toList());
      if (!mounted) return;
      Navigator.of(context).pushReplacement(
        MaterialPageRoute(builder: (_) => GroupChatPage(group: g)),
      );
    } on ApiException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(e.message)));
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('建群失败，请重试')));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('发起群聊')),
      body: ListenableBuilder(
        listenable: appState,
        builder: (context, _) {
          final friends = appState.friends;
          return Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 12, 12, 4),
                child: TextField(
                  controller: _nameCtrl,
                  enabled: !_busy,
                  maxLength: 32,
                  decoration: const InputDecoration(
                    labelText: '群名称（可选）',
                    hintText: '不填则默认为「群聊」',
                    prefixIcon: Icon(Icons.group_outlined),
                    border: OutlineInputBorder(),
                    counterText: '',
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 6),
                child: Row(
                  children: [
                    const Icon(Icons.people_outline,
                        size: 16, color: Colors.grey),
                    const SizedBox(width: 6),
                    Text('选择好友（已选 ${_selected.length} 人）',
                        style:
                            const TextStyle(color: Colors.grey, fontSize: 12)),
                  ],
                ),
              ),
              Expanded(
                child: friends.isEmpty
                    ? const Center(
                        child: Text('还没有好友\n先到通讯录添加好友再发起群聊',
                            textAlign: TextAlign.center,
                            style: TextStyle(color: Colors.grey, height: 1.6)),
                      )
                    : ListView.separated(
                        itemCount: friends.length,
                        separatorBuilder: (_, _) =>
                            const Divider(height: 1, indent: 72),
                        itemBuilder: (context, i) {
                          final f = friends[i];
                          return CheckboxListTile(
                            value: _selected.contains(f.id),
                            onChanged: _busy
                                ? null
                                : (v) => setState(() {
                                      if (v == true) {
                                        _selected.add(f.id);
                                      } else {
                                        _selected.remove(f.id);
                                      }
                                    }),
                            secondary: UserAvatar(user: f),
                            title: Text(f.nickname,
                                maxLines: 1, overflow: TextOverflow.ellipsis),
                            subtitle: Text(f.baozaifanId.isEmpty
                                ? '@${f.username}'
                                : '煲仔饭号：${f.baozaifanId}'),
                            controlAffinity: ListTileControlAffinity.trailing,
                          );
                        },
                      ),
              ),
              SafeArea(
                top: false,
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: SizedBox(
                    width: double.infinity,
                    child: FilledButton(
                      onPressed: (_busy || _selected.isEmpty) ? null : _create,
                      style: FilledButton.styleFrom(
                        backgroundColor: const Color(0xFF0067C0),
                        padding: const EdgeInsets.symmetric(vertical: 14),
                      ),
                      child: _busy
                          ? const SizedBox(
                              width: 20,
                              height: 20,
                              child: CircularProgressIndicator(
                                  strokeWidth: 2, color: Colors.white),
                            )
                          : Text(_selected.isEmpty
                              ? '请选择好友'
                              : '创建群聊（${_selected.length} 人）'),
                    ),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}
