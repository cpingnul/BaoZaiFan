import 'package:material_ui/material_ui.dart';

import '../app_state.dart';
import '../widgets/setting_group.dart';
import '../widgets/user_avatar.dart';
import 'profile_page.dart';
import 'settings_page.dart';

/// 「我」标签页：顶部个人信息卡片 + 设置入口。
class MeTab extends StatelessWidget {
  const MeTab({super.key});

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: appState,
      builder: (context, _) {
        final me = appState.me;
        if (me == null) return const SizedBox.shrink();
        return ListView(
          padding: const EdgeInsets.only(bottom: 24),
          children: [
            Material(
              color: Colors.white,
              child: InkWell(
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute(builder: (_) => const ProfilePage()),
                ),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(20, 24, 16, 24),
                  child: Row(
                    children: [
                      UserAvatar(user: me, radius: 32),
                      const SizedBox(width: 16),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              me.nickname,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                  fontSize: 20, fontWeight: FontWeight.w600),
                            ),
                            const SizedBox(height: 6),
                            Text(
                              me.baozaifanId.isEmpty
                                  ? '@${me.username}'
                                  : '煲仔饭号：${me.baozaifanId}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                  fontSize: 13, color: Colors.grey),
                            ),
                          ],
                        ),
                      ),
                      const Icon(Icons.chevron_right, color: Colors.grey),
                    ],
                  ),
                ),
              ),
            ),
            SettingGroup(children: [
              ListTile(
                leading: const Icon(Icons.settings_outlined),
                title: const Text('设置'),
                trailing: const Icon(Icons.chevron_right, color: Colors.grey),
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute(builder: (_) => const SettingsPage()),
                ),
              ),
            ]),
          ],
        );
      },
    );
  }
}
