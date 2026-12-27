import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../api.dart';
import '../app_state.dart';
import '../utils/image_picker.dart';
import '../widgets/fluent_menu.dart';
import '../widgets/setting_group.dart';
import '../widgets/user_avatar.dart';

/// 「个人信息」：头像、名字（可修改）、账号（登录用，不可修改）、煲仔饭号（可修改、可被搜索）。
class ProfilePage extends StatelessWidget {
  const ProfilePage({super.key});

  static String? _guessImageMime(List<int> b) {
    if (b.length >= 8 &&
        b[0] == 0x89 &&
        b[1] == 0x50 &&
        b[2] == 0x4E &&
        b[3] == 0x47) {
      return 'image/png';
    }
    if (b.length >= 3 && b[0] == 0xFF && b[1] == 0xD8 && b[2] == 0xFF) {
      return 'image/jpeg';
    }
    if (b.length >= 6 &&
        b[0] == 0x47 &&
        b[1] == 0x49 &&
        b[2] == 0x46 &&
        b[3] == 0x38) {
      return 'image/gif';
    }
    if (b.length >= 12 &&
        b[0] == 0x52 &&
        b[1] == 0x49 &&
        b[2] == 0x46 &&
        b[3] == 0x46 &&
        b[8] == 0x57 &&
        b[9] == 0x45 &&
        b[10] == 0x42 &&
        b[11] == 0x50) {
      return 'image/webp';
    }
    return null;
  }

  Future<void> _changeAvatar(BuildContext anchorContext) async {
    final me = appState.me;
    if (me == null) return;
    final action = await showAnchoredMenu<String>(anchorContext, [
      fluentMenuItem('pick', Icons.photo_library_outlined, '从相册 / 文件选择'),
      if (me.avatarVersion > 0)
        fluentMenuItem('remove', Icons.restart_alt, '恢复默认头像'),
    ]);
    if (action == null || !anchorContext.mounted) return;
    final messenger = ScaffoldMessenger.of(anchorContext);
    void snack(String text) =>
        messenger.showSnackBar(SnackBar(content: Text(text)));

    if (action == 'remove') {
      try {
        await appState.removeAvatar();
        snack('已恢复默认头像');
      } on ApiException catch (e) {
        snack(e.message);
      } catch (_) {
        snack('操作失败，请重试');
      }
      return;
    }
    try {
      final bytes = await pickImageFile();
      if (bytes == null) return;
      if (bytes.isEmpty) {
        snack('图片内容为空');
        return;
      }
      if (bytes.length > 2 * 1024 * 1024) {
        snack('头像图片不能超过 2MB');
        return;
      }
      final mime = _guessImageMime(bytes);
      if (mime == null) {
        snack('仅支持 PNG / JPEG / GIF / WebP 图片');
        return;
      }
      await appState.updateAvatar(bytes, mime);
      snack('头像已更新');
    } on ApiException catch (e) {
      snack(e.message);
    } on PlatformException catch (e) {
      snack(e.message ?? '选择图片失败');
    } on UnsupportedError catch (e) {
      snack(e.message ?? '当前平台暂不支持选择图片');
    } catch (_) {
      snack('上传失败，请重试');
    }
  }

  Future<void> _editName(BuildContext context) async {
    final me = appState.me;
    if (me == null) return;
    final name = await showDialog<String>(
      context: context,
      builder: (_) => _EditTextDialog(
        title: '修改名字',
        initial: me.nickname,
        hint: '请输入名字',
        maxLength: 32,
      ),
    );
    if (name == null || !context.mounted) return;
    final trimmed = name.trim();
    if (trimmed.isEmpty) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('名字不能为空')));
      return;
    }
    if (trimmed == me.nickname) return;
    try {
      await appState.updateNickname(trimmed);
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('名字已更新')));
      }
    } on ApiException catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(e.message)));
      }
    } catch (_) {
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('保存失败，请重试')));
      }
    }
  }

  Future<void> _editBaozaifanId(BuildContext context) async {
    final me = appState.me;
    if (me == null) return;
    final value = await showDialog<String>(
      context: context,
      builder: (_) => _EditTextDialog(
        title: '修改煲仔饭号',
        initial: me.baozaifanId,
        hint: '4~20 位字母、数字或下划线',
        helper: '以字母开头，别人可以用它搜索到你',
        maxLength: 20,
      ),
    );
    if (value == null || !context.mounted) return;
    final trimmed = value.trim();
    if (trimmed.isEmpty) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('煲仔饭号不能为空')));
      return;
    }
    if (trimmed == me.baozaifanId) return;
    try {
      await appState.updateBaozaifanId(trimmed);
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('煲仔饭号已更新')));
      }
    } on ApiException catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(e.message)));
      }
    } catch (_) {
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('保存失败，请重试')));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('个人信息')),
      body: ListenableBuilder(
        listenable: appState,
        builder: (context, _) {
          final me = appState.me;
          if (me == null) return const SizedBox.shrink();
          return ListView(
            children: [
              SettingGroup(children: [
                Builder(
                  builder: (tileCtx) => ListTile(
                    title: const Text('头像'),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        UserAvatar(user: me, radius: 24),
                        const Icon(Icons.chevron_right, color: Colors.grey),
                      ],
                    ),
                    onTap: () => _changeAvatar(tileCtx),
                  ),
                ),
                ListTile(
                  title: const Text('名字'),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 180),
                        child: Text(
                          me.nickname,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(color: Colors.grey),
                        ),
                      ),
                      const Icon(Icons.chevron_right, color: Colors.grey),
                    ],
                  ),
                  onTap: () => _editName(context),
                ),
                ListTile(
                  title: const Text('账号'),
                  subtitle: const Text('用于登录',
                      style: TextStyle(fontSize: 12, color: Colors.grey)),
                  trailing: Text(
                    me.username,
                    style: const TextStyle(color: Colors.grey),
                  ),
                ),
                ListTile(
                  title: const Text('煲仔饭号'),
                  subtitle: const Text('用于搜索添加好友',
                      style: TextStyle(fontSize: 12, color: Colors.grey)),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 170),
                        child: Text(
                          me.baozaifanId,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(color: Colors.grey),
                        ),
                      ),
                      const Icon(Icons.chevron_right, color: Colors.grey),
                    ],
                  ),
                  onTap: () => _editBaozaifanId(context),
                ),
              ]),
            ],
          );
        },
      ),
    );
  }
}

class _EditTextDialog extends StatefulWidget {
  const _EditTextDialog({
    required this.title,
    required this.initial,
    required this.hint,
    required this.maxLength,
    this.helper,
  });

  final String title;
  final String initial;
  final String hint;
  final int maxLength;
  final String? helper;

  @override
  State<_EditTextDialog> createState() => _EditTextDialogState();
}

class _EditTextDialogState extends State<_EditTextDialog> {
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
        decoration: InputDecoration(
          hintText: widget.hint,
          helperText: widget.helper,
          helperMaxLines: 2,
        ),
        onSubmitted: (v) => Navigator.pop(context, v),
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
