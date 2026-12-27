import 'package:material_ui/material_ui.dart';

import '../api.dart';
import '../app_state.dart';
import '../widgets/user_avatar.dart';

/// 邀请好友入群：只列出还不在群里的好友。
class InviteMembersPage extends StatefulWidget {
  const InviteMembersPage({
    super.key,
    required this.groupId,
    required this.existingIds,
  });

  final int groupId;
  final Set<int> existingIds;

  @override
  State<InviteMembersPage> createState() => _InviteMembersPageState();
}

class _InviteMembersPageState extends State<InviteMembersPage> {
  final Set<int> _selected = {};
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      appState.refreshFriends();
    });
  }

  Future<void> _invite() async {
    if (_busy || _selected.isEmpty) return;
    setState(() => _busy = true);
    try {
      await appState.addGroupMembers(widget.groupId, _selected.toList());
      if (!mounted) return;
      Navigator.of(context).pop(true);
    } on ApiException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(e.message)));
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('邀请失败，请重试')));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('邀请好友')),
      body: ListenableBuilder(
        listenable: appState,
        builder: (context, _) {
          final candidates = appState.friends
              .where((f) => !widget.existingIds.contains(f.id))
              .toList();
          return Column(
            children: [
              Expanded(
                child: candidates.isEmpty
                    ? const Center(
                        child: Text('没有可以邀请的好友了',
                            style: TextStyle(color: Colors.grey)),
                      )
                    : ListView.separated(
                        itemCount: candidates.length,
                        separatorBuilder: (_, _) =>
                            const Divider(height: 1, indent: 72),
                        itemBuilder: (context, i) {
                          final f = candidates[i];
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
                      onPressed: (_busy || _selected.isEmpty) ? null : _invite,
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
                          : Text('邀请（${_selected.length} 人）'),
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
