import 'package:material_ui/material_ui.dart';

import '../app_state.dart';

/// 全屏图片预览，可双指 / 滚轮缩放。
class ImagePreviewPage extends StatelessWidget {
  const ImagePreviewPage({super.key, required this.fileId});

  final int fileId;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        elevation: 0,
      ),
      body: Center(
        child: InteractiveViewer(
          minScale: 0.8,
          maxScale: 4,
          child: Image.network(
            appState.fileUrl(fileId),
            fit: BoxFit.contain,
            headers: {'Authorization': 'Bearer ${appState.api.token ?? ''}'},
            loadingBuilder: (context, child, progress) => progress == null
                ? child
                : const CircularProgressIndicator(color: Colors.white),
            errorBuilder: (_, _, _) => const Icon(
              Icons.broken_image_outlined,
              color: Colors.white54,
              size: 64,
            ),
          ),
        ),
      ),
    );
  }
}
