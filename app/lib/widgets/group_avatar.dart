import 'package:material_ui/material_ui.dart';

import '../app_state.dart';
import '../models.dart';

/// 群头像：有自定义头像时从服务端加载，否则显示「群名首字 + 底色」。
class GroupAvatar extends StatelessWidget {
  const GroupAvatar({super.key, required this.group, this.radius = 22});

  final Group group;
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

  Widget _defaultAvatar() {
    final color = _palette[group.id.abs() % _palette.length];
    final name = group.name.isNotEmpty ? group.name : '群';
    final initial = String.fromCharCode(name.runes.first).toUpperCase();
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
    if (group.avatarVersion <= 0) return _defaultAvatar();
    final url =
        '${appState.api.baseUrl}/api/groups/${group.id}/avatar?v=${group.avatarVersion}';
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
