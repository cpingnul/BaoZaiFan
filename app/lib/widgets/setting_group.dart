import 'package:material_ui/material_ui.dart';

/// 设置分组列表：白底 + 分隔线，组与组之间由页面背景色隔开。
class SettingGroup extends StatelessWidget {
  const SettingGroup({
    super.key,
    required this.children,
    this.margin = const EdgeInsets.only(top: 12),
  });

  final List<Widget> children;
  final EdgeInsetsGeometry margin;

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: margin,
      color: Colors.white,
      child: Column(
        children: [
          for (var i = 0; i < children.length; i++) ...[
            if (i > 0) const Divider(height: 1, indent: 16),
            children[i],
          ],
        ],
      ),
    );
  }
}
