import 'package:material_ui/material_ui.dart';

import '../app_state.dart';
import '../widgets/setting_group.dart';
import 'change_password_page.dart';
import 'profile_page.dart';

/// 「设置」：个人信息、修改密码、服务器地址、关于、退出登录。
class SettingsPage extends StatelessWidget {
  const SettingsPage({super.key});

  static const String appVersion = '1.2.0';

  Future<void> _showAbout(BuildContext context) async {
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('关于煲仔饭'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.chat_bubble_rounded,
                size: 48, color: Color(0xFF0067C0)),
            const SizedBox(height: 12),
            const Text('煲仔饭',
                style: TextStyle(fontSize: 20, fontWeight: FontWeight.w600)),
            const SizedBox(height: 4),
            const Text('版本 $appVersion',
                style: TextStyle(color: Colors.grey, fontSize: 13)),
            const SizedBox(height: 12),
            const Text('即时通讯测试版', style: TextStyle(fontSize: 13)),
          ],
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

  Future<void> _confirmLogout(BuildContext context) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('退出登录'),
        content: const Text('确定要退出当前账号吗？'),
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
    if (ok != true || !context.mounted) return;
    // 先回到根路由再退出，避免设置页盖在登录页之上
    Navigator.of(context).popUntil((r) => r.isFirst);
    await appState.logout();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('设置')),
      body: ListView(
        padding: const EdgeInsets.only(bottom: 32),
        children: [
          SettingGroup(children: [
            ListTile(
              title: const Text('个人信息'),
              trailing: const Icon(Icons.chevron_right, color: Colors.grey),
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute(builder: (_) => const ProfilePage()),
              ),
            ),
          ]),
          SettingGroup(children: [
            ListTile(
              title: const Text('修改密码'),
              trailing: const Icon(Icons.chevron_right, color: Colors.grey),
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute(builder: (_) => const ChangePasswordPage()),
              ),
            ),
          ]),
          SettingGroup(children: [
            ListTile(
              title: const Text('服务器地址'),
              subtitle: Text(appState.api.baseUrl,
                  style: const TextStyle(color: Colors.grey)),
            ),
          ]),
          SettingGroup(children: [
            ListTile(
              title: const Text('关于煲仔饭'),
              trailing: const Icon(Icons.chevron_right, color: Colors.grey),
              onTap: () => _showAbout(context),
            ),
          ]),
          SettingGroup(
            margin: const EdgeInsets.only(top: 24),
            children: [
              ListTile(
                title: const Center(
                  child: Text(
                    '退出登录',
                    style: TextStyle(color: Color(0xFFC42B1C), fontSize: 16),
                  ),
                ),
                onTap: () => _confirmLogout(context),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
