import 'package:material_ui/material_ui.dart';

/// Fluent 风格的菜单项：小图标 + 短文字，紧凑高度。
PopupMenuItem<T> fluentMenuItem<T>(
  T value,
  IconData icon,
  String label, {
  Color? color,
}) {
  final c = color ?? const Color(0xFF1A1A1A);
  return PopupMenuItem<T>(
    value: value,
    height: 36,
    padding: const EdgeInsets.symmetric(horizontal: 12),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 16, color: c),
        const SizedBox(width: 10),
        Text(label, style: TextStyle(fontSize: 13, color: c)),
      ],
    ),
  );
}

/// 在锚点控件下方弹出小菜单（替代底部弹出面板）。
Future<T?> showAnchoredMenu<T>(
  BuildContext anchorContext,
  List<PopupMenuEntry<T>> items,
) {
  final overlay =
      Overlay.of(anchorContext).context.findRenderObject() as RenderBox;
  Offset anchor = const Offset(120, 120);
  final box = anchorContext.findRenderObject() as RenderBox?;
  if (box != null && box.hasSize) {
    anchor = box.localToGlobal(Offset(0, box.size.height + 4));
  }
  final local = overlay.globalToLocal(anchor);
  final position = RelativeRect.fromRect(
    Rect.fromLTWH(local.dx, local.dy, 0, 0),
    Offset.zero & overlay.size,
  );
  return showMenu<T>(
    context: anchorContext,
    position: position,
    items: items,
    color: Colors.white,
    elevation: 6,
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(6),
      side: const BorderSide(color: Color(0xFFE0E0E0)),
    ),
  );
}

/// 在指定全局坐标处弹出小菜单（长按 / 右键）。
Future<T?> showMenuAt<T>(
  BuildContext context,
  Offset globalPosition,
  List<PopupMenuEntry<T>> items,
) {
  final overlay = Overlay.of(context).context.findRenderObject() as RenderBox;
  final local = overlay.globalToLocal(globalPosition);
  final position = RelativeRect.fromRect(
    Rect.fromLTWH(local.dx, local.dy, 0, 0),
    Offset.zero & overlay.size,
  );
  return showMenu<T>(
    context: context,
    position: position,
    items: items,
    color: Colors.white,
    elevation: 6,
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(6),
      side: const BorderSide(color: Color(0xFFE0E0E0)),
    ),
  );
}
