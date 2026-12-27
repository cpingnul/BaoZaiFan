import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../api.dart';
import '../app_state.dart';
import '../models.dart';
import '../utils/image_picker.dart';
import '../widgets/fluent_menu.dart';
import '../widgets/group_avatar.dart';
import '../widgets/setting_group.dart';
import '../widgets/user_avatar.dart';
import 'invite_members_page.dart';

/// 群信息：群头像、群名称、群公告、成员列表、邀请好友、转让 / 移出 / 退出 / 解散。
class GroupInfoPage extends StatefulWidget {
  const GroupInfoPage({super.key, required this.group});

  final Group group;

  @override
  State<GroupInfoPage> createState() => _GroupInfoPageState();
}

class _GroupInfoPageState extends State<GroupInfoPage> {
  GroupDetail? _detail;
  bool _loading = true;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final d = await appState.fetchGroupDetail(widget.group.id);
      if (mounted) {
        setState(() {
          _detail = d;
          _loading = false;
        });
      }
    } catch (e) {
      if (!mounted) return;
      setState(() => _loading = false);
      _snack(e is ApiException ? e.message : '加载群信息失败');
    }
  }

  void _snack(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  bool get _isOwner =>
      _detail != null && _detail!.group.ownerId == appState.me?.id;

  Future<void> _changeGroupAvatar(BuildContext anchorContext) async {
    final group = _detail?.group;
    if (group == null) return;
    final action = await showAnchoredMenu<String>(anchorContext, [
      fluentMenuItem('pick', Icons.photo_library_outlined, '从相册 / 文件选择'),
      if (group.avatarVersion > 0)
        fluentMenuItem('remove', Icons.restart_alt, '恢复默认群头像'),
    ]);
    if (action == null || !mounted) return;
    try {
      if (action == 'remove') {
        await appState.removeGroupAvatar(group.id);
        await _load();
        _snack('已恢复默认群头像');
        return;
      }
      final bytes = await pickImageFile();
      if (bytes == null) return;
      if (bytes.isEmpty) {
        _snack('图片内容为空');
        return;
      }
      if (bytes.length > 2 * 1024 * 1024) {
        _snack('头像图片不能超过 2MB');
        return;
      }
      final mime = guessImageMime(bytes);
      if (mime == null) {
        _snack('仅支持 PNG / JPEG / GIF / WebP 图片');
        return;
      }
      await appState.updateGroupAvatar(group.id, bytes, mime);
      await _load();
      _snack('群头像已更新');
    } on ApiException catch (e) {
      _snack(e.message);
    } on PlatformException catch (e) {
      _snack(e.message ?? '选择图片失败');
    } on UnsupportedError catch (e) {
      _snack(e.message ?? '当前平台暂不支持选择图片');
    } catch (_) {
      _snack('上传失败，请重试');
    }
  }

  Future<void> _editName() async {
    final group = _detail?.group;
    if (group == null) return;
    final value = await showDialog<String>(
      context: context,
      builder: (_) => _EditDialog(
        title: '修改群名称',
        initial: group.name,
        hint: '请输入群名称',
        maxLength: 32,
      ),
    );
    if (value == null || !mounted) return;
    final name = value.trim();
    if (name.isEmpty) {
      _snack('群名称不能为空');
      return;
    }
    if (name == group.name) return;
    try {
      await appState.renameGroup(group.id, name);
      await _load();
      _snack('群名称已修改');
    } on ApiException catch (e) {
      _snack(e.message);
    } catch (_) {
      _snack('保存失败，请重试');
    }
  }

  Future<void> _editNotice() async {
    final group = _detail?.group;
    if (group == null) return;
    final value = await showDialog<String>(
      context: context,
      builder: (_) => _EditDialog(
        title: '修改群公告',
        initial: group.notice,
        hint: '输入群公告内容',
        maxLength: 500,
        maxLines: 5,
      ),
    );
    if (value == null || !mounted) return;
    try {
      await appState.updateGroupNotice(group.id, value.trim());
      await _load();
      _snack('群公告已更新');
    } on ApiException catch (e) {
      _snack(e.message);
    } catch (_) {
      _snack('保存失败，请重试');
    }
  }

  Future<void> _invite() async {
    final existing =
        (_detail?.members ?? const <User>[]).map((u) => u.id).toSet();
    final ok = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => InviteMembersPage(
          groupId: widget.group.id,
          existingIds: existing,
        ),
      ),
    );
    if (ok == true) {
      await _load();
      _snack('已邀请好友入群');
    }
  }

  Future<void> _removeMember(User u) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('移出群聊'),
        content: Text('确定把「${u.nickname}」移出群聊吗？'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: FilledButton.styleFrom(
                backgroundColor: const Color(0xFFC42B1C)),
            child: const Text('移出'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    try {
      setState(() => _busy = true);
      await appState.removeGroupMember(widget.group.id, u.id);
      await _load();
      _snack('已将 ${u.nickname} 移出群聊');
    } on ApiException catch (e) {
      _snack(e.message);
    } catch (_) {
      _snack('操作失败，请重试');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _transferOwner(User u) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('转让群主'),
        content: Text('确定把群主转让给「${u.nickname}」吗？转让后你将不再是群主。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('转让'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    try {
      setState(() => _busy = true);
      await appState.transferGroupOwner(widget.group.id, u.id);
      await _load();
      _snack('已将群主转让给 ${u.nickname}');
    } on ApiException catch (e) {
      _snack(e.message);
    } catch (_) {
      _snack('操作失败，请重试');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _leaveGroup() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('退出群聊'),
        content: Text('确定退出群聊「${_detail?.group.name ?? widget.group.name}」吗？'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: FilledButton.styleFrom(
                backgroundColor: const Color(0xFFC42B1C)),
            child: const Text('退出'),
          ),
        ],
      ),
    );
    final me = appState.me;
    if (ok != true || !mounted || me == null) return;
    try {
      final messenger = ScaffoldMessenger.of(context);
      await appState.removeGroupMember(widget.group.id, me.id);
      if (!mounted) return;
      Navigator.of(context).popUntil((r) => r.isFirst);
      messenger.showSnackBar(const SnackBar(content: Text('已退出群聊')));
    } on ApiException catch (e) {
      _snack(e.message);
    } catch (_) {
      _snack('操作失败，请重试');
    }
  }

  Future<void> _disbandGroup() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('解散群聊'),
        content: Text('确定解散群聊「${_detail?.group.name ?? widget.group.name}」吗？解散后所有成员都将退出，且无法恢复。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: FilledButton.styleFrom(
                backgroundColor: const Color(0xFFC42B1C)),
            child: const Text('解散'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    try {
      final messenger = ScaffoldMessenger.of(context);
      await appState.disbandGroup(widget.group.id);
      if (!mounted) return;
      Navigator.of(context).popUntil((r) => r.isFirst);
      messenger.showSnackBar(const SnackBar(content: Text('群聊已解散')));
    } on ApiException catch (e) {
      _snack(e.message);
    } catch (_) {
      _snack('操作失败，请重试');
    }
  }

  @override
  Widget build(BuildContext context) {
    final me = appState.me;
    final detail = _detail;
    return Scaffold(
      appBar: AppBar(title: const Text('群信息')),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : detail == null
              ? const Center(
                  child: Text('加载失败', style: TextStyle(color: Colors.grey)),
                )
              : ListView(
                  padding: const EdgeInsets.only(bottom: 32),
                  children: [
                    SettingGroup(children: [
                      Builder(
                        builder: (tileCtx) => ListTile(
                          title: const Text('群头像'),
                          trailing: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              GroupAvatar(group: detail.group, radius: 24),
                              if (_isOwner)
                                const Icon(Icons.chevron_right,
                                    color: Colors.grey),
                            ],
                          ),
                          onTap: _isOwner
                              ? () => _changeGroupAvatar(tileCtx)
                              : null,
                        ),
                      ),
                      ListTile(
                        title: const Text('群名称'),
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            ConstrainedBox(
                              constraints: const BoxConstraints(maxWidth: 180),
                              child: Text(
                                detail.group.name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(color: Colors.grey),
                              ),
                            ),
                            if (_isOwner)
                              const Icon(Icons.chevron_right, color: Colors.grey),
                          ],
                        ),
                        onTap: _isOwner ? _editName : null,
                      ),
                      ListTile(
                        title: const Text('群公告'),
                        subtitle: Text(
                          detail.group.notice.isEmpty
                              ? '未设置'
                              : detail.group.notice,
                          maxLines: 3,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(color: Colors.grey),
                        ),
                        trailing: _isOwner
                            ? const Icon(Icons.chevron_right, color: Colors.grey)
                            : null,
                        onTap: _isOwner ? _editNotice : null,
                      ),
                    ]),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 16, 16, 6),
                      child: Row(
                        children: [
                          Text('群成员（${detail.members.length}）',
                              style: const TextStyle(
                                  color: Colors.grey, fontSize: 12)),
                          const Spacer(),
                          TextButton.icon(
                            onPressed: _busy ? null : _invite,
                            icon: const Icon(Icons.person_add_alt_1, size: 18),
                            label: const Text('邀请好友'),
                          ),
                        ],
                      ),
                    ),
                    SettingGroup(
                      margin: EdgeInsets.zero,
                      children: detail.members.map((u) {
                        final isOwner = u.id == detail.group.ownerId;
                        return ListTile(
                          leading: UserAvatar(user: u),
                          title: Row(
                            children: [
                              Flexible(
                                child: Text(
                                  u.nickname,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              if (isOwner)
                                Padding(
                                  padding: const EdgeInsets.only(left: 6),
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 6, vertical: 1),
                                    decoration: BoxDecoration(
                                      color: const Color(0xFF0067C0),
                                      borderRadius: BorderRadius.circular(4),
                                    ),
                                    child: const Text('群主',
                                        style: TextStyle(
                                            color: Colors.white, fontSize: 10)),
                                  ),
                                ),
                            ],
                          ),
                          subtitle: Text(u.baozaifanId.isEmpty
                              ? '@${u.username}'
                              : '煲仔饭号：${u.baozaifanId}'),
                          trailing: (_isOwner && u.id != me?.id)
                              ? PopupMenuButton<String>(
                                  tooltip: '管理成员',
                                  enabled: !_busy,
                                  onSelected: (v) {
                                    if (v == 'transfer') _transferOwner(u);
                                    if (v == 'remove') _removeMember(u);
                                  },
                                  itemBuilder: (_) => const [
                                    PopupMenuItem(
                                      value: 'transfer',
                                      child: Text('转让群主'),
                                    ),
                                    PopupMenuItem(
                                      value: 'remove',
                                      child: Text('移出群聊',
                                          style: TextStyle(
                                              color: Color(0xFFC42B1C))),
                                    ),
                                  ],
                                )
                              : null,
                        );
                      }).toList(),
                    ),
                    SettingGroup(
                      margin: const EdgeInsets.only(top: 24),
                      children: [
                        ListTile(
                          title: const Center(
                            child: Text(
                              '退出群聊',
                              style: TextStyle(
                                  color: Color(0xFFC42B1C), fontSize: 16),
                            ),
                          ),
                          onTap: _leaveGroup,
                        ),
                      ],
                    ),
                    if (_isOwner)
                      SettingGroup(
                        margin: const EdgeInsets.only(top: 12),
                        children: [
                          ListTile(
                            title: const Center(
                              child: Text(
                                '解散群聊',
                                style: TextStyle(
                                    color: Color(0xFFC42B1C), fontSize: 16),
                              ),
                            ),
                            onTap: _disbandGroup,
                          ),
                        ],
                      ),
                  ],
                ),
    );
  }
}

class _EditDialog extends StatefulWidget {
  const _EditDialog({
    required this.title,
    required this.initial,
    required this.hint,
    required this.maxLength,
    this.maxLines = 1,
  });

  final String title;
  final String initial;
  final String hint;
  final int maxLength;
  final int maxLines;

  @override
  State<_EditDialog> createState() => _EditDialogState();
}

class _EditDialogState extends State<_EditDialog> {
  late final TextEditingController _ctrl;

  @override
  void initState() {
    super.initState();
    _ctrl = TextEditingController(text: widget.initial);
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.title),
      content: TextField(
        controller: _ctrl,
        autofocus: true,
        maxLength: widget.maxLength,
        maxLines: widget.maxLines,
        minLines: widget.maxLines > 1 ? 3 : 1,
        decoration: InputDecoration(hintText: widget.hint),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, _ctrl.text),
          child: const Text('保存'),
        ),
      ],
    );
  }
}
