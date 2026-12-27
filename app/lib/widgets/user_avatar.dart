import 'package:material_ui/material_ui.dart';

import '../app_state.dart';
import '../models.dart';

/// 用户头像：有自定义头像时从服务端加载图片，否则显示「昵称首字 + 底色」的默认头像。
class UserAvatar extends StatelessWidget {
  const UserAvatar({super.key, required this.user, this.radius = 22});

  final User user;
  final double radius;

  static const List<Color> _palette = [
    Color(0xFF5B8FF9),
    Color(0xFF61DDAA),
    Color(0xFFF6BD16),
    Color(0xFF7262FD),
    Color(0xFF78D3F8),
    Color(0xFFF08BB4),
    Color(0xFFF6903D),
    Color(0xFF008685),
  ];

  String? get _avatarUrl {
    if (user.avatarVersion <= 0) return null;
    return '${appState.api.baseUrl}/api/users/${user.id}/avatar?v=${user.avatarVersion}';
  }

  Widget _defaultAvatar() {
    final color = _palette[user.id.abs() % _palette.length];
    final name = user.nickname.isNotEmpty ? user.nickname : user.username;
    final initial = name.isNotEmpty
        ? String.fromCharCode(name.runes.first).toUpperCase()
        : '?';
    return CircleAvatar(
      radius: radius,
      backgroundColor: color,
      child: Text(
        initial,
        style: TextStyle(
          color: Colors.white,
          fontSize: radius * 0.8,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final url = _avatarUrl;
    if (url == null) return _defaultAvatar();
    return ClipOval(
      child: Image.network(
        url,
        width: radius * 2,
        height: radius * 2,
        fit: BoxFit.cover,
        headers: {'Authorization': 'Bearer ${appState.api.token ?? ''}'},
        errorBuilder: (_, _, _) => _defaultAvatar(),
        loadingBuilder: (context, child, progress) =>
            progress == null ? child : _defaultAvatar(),
      ),
    );
  }
}
